#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""Builds, signs, notarizes and packages a Flow release, and writes the
Sparkle feed entry for it. Nothing leaves this Mac except the notarization
upload to Apple, unless --publish or --tap is given.

  uv run scripts/release.py 0.1.0            build dist/Flow-0.1.0.dmg and dist/appcast.xml
  uv run scripts/release.py 0.1.0 --no-wait  the same, but return while Apple is still
                                             notarizing; rerun to check again
  uv run scripts/release.py 0.1.1-rc.1       a release candidate: a GitHub pre-release with
                                             only the DMG, never offered as an update
  uv run scripts/release.py 0.1.0 --publish  publish exactly those files: push the branch
                                             and tag, create the GitHub release, and point
                                             the Homebrew cask at it
  uv run scripts/release.py 0.1.0 --tap      point the Homebrew cask at a release that is
                                             already published

Needs: a Developer ID Application certificate for TEAM, the NOTARY_PROFILE
notarytool keychain profile, the Sparkle private key in the keychain,
create-dmg, and gh with push access to TAP.
"""

import argparse
import base64
import json
import os
import re
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET
from datetime import datetime, timezone
from email.utils import format_datetime
from pathlib import Path

TEAM = "DP5STKBRSS"
REPO = "thetinygoat/flow"
NOTARY_PROFILE = "flow-notary"
MINIMUM_SYSTEM = "26.0"
SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
FEED_KEEP = 15
CHANGELOG = "https://getflowterm.app/changelog/"
TAP = "thetinygoat/homebrew-tap"
CASK_PATH = "Casks/flowterm.rb"

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build" / "release"
DIST = ROOT / "dist"
APP = BUILD / "Build" / "Products" / "Release" / "Flow.app"


class ReleaseError(Exception):
    pass


def step(message):
    print(f"\n==> {message}", flush=True)


def run(*args, check=True, capture=False, quiet=False):
    """quiet keeps the command's output off the terminal, unless it fails,
    when its error output is part of the error."""
    result = subprocess.run(
        [str(arg) for arg in args],
        cwd=ROOT,
        text=True,
        stdout=subprocess.PIPE if capture or quiet else None,
        stderr=subprocess.PIPE if quiet else None,
    )
    if check and result.returncode != 0:
        message = f"{args[0]} failed (exit {result.returncode}): {' '.join(map(str, args))}"
        if quiet and result.stderr and result.stderr.strip():
            message += "\n" + result.stderr.strip()
        raise ReleaseError(message)
    return result


def output(*args):
    return run(*args, capture=True).stdout.strip()


def succeeds(*args):
    return run(*args, check=False, quiet=True).returncode == 0


# --- Decisions, kept free of side effects so they can be tested ---


def tag_action(tag, tag_commit, head, pushed):
    """A tag that was never pushed can follow HEAD when a failed build is
    fixed and rerun; a pushed tag is never moved."""
    if tag_commit is None:
        return "create"
    if tag_commit == head:
        return "keep"
    if pushed:
        raise ReleaseError(f"{tag} is already pushed at another commit")
    return "move"


def notarization_result(text):
    """Apple's verdict and submission id, or ("unknown", None) when notarytool
    gave no readable answer."""
    try:
        data = json.loads(text)
        return data.get("status", "unknown"), data.get("id")
    except (json.JSONDecodeError, AttributeError):
        return "unknown", None


VERSION = re.compile(r"\d+\.\d+\.\d+(-rc\.\d+)?")


def is_prerelease(version):
    return "-" in version


def can_resume(state, version, tag_commit):
    """A build in dist/ is picked up again only if it is this version, built
    from the commit the tag still points at."""
    return bool(state) and state.get("version") == version and tag_commit is not None \
        and state.get("commit") == tag_commit


def parse_sign_update(text):
    match = re.search(r'sparkle:edSignature="([^"]+)"\s+length="(\d+)"', text)
    if not match:
        raise ReleaseError("sign_update produced no signature")
    return match.group(1), int(match.group(2))


def developer_id(find_identity_output, team):
    match = re.search(rf'"(Developer ID Application: .*\({team}\))"', find_identity_output)
    return match.group(1) if match else None


def cask(version, sha256):
    """The whole cask, rewritten on every release, so it is changed here and
    never by hand in the tap.

    It leaves out auto_updates: with it, brew upgrade skips the app, and
    people who turn off Sparkle's checks to update through Homebrew would
    never be updated."""
    return f'''cask "flowterm" do
  version "{version}"
  sha256 "{sha256}"

  url "https://github.com/{REPO}/releases/download/v#{{version}}/Flow-#{{version}}.dmg"
  name "Flow"
  desc "Calmer terminal for everyday work"
  homepage "https://getflowterm.app/"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :tahoe

  app "Flow.app"

  zap trash: [
    "~/.config/flow",
    "~/Library/Application Support/flow",
    "~/Library/Caches/dev.thetinygoat.flow",
    "~/Library/HTTPStorages/dev.thetinygoat.flow",
    "~/Library/HTTPStorages/dev.thetinygoat.flow.binarycookies",
    "~/Library/Preferences/dev.thetinygoat.flow.plist",
    "~/Library/Saved Application State/dev.thetinygoat.flow.savedState",
  ]
end
'''


def ghosttykit_problem(built, checked_out, pinned):
    """Why the libghostty in Vendor/ can't go into a release, or None. It
    must have been built from what is checked out, and that must be the
    commit the repository pins, with no local changes."""
    if built != checked_out:
        return "libghostty is out of date or unrecorded; rebuild it with scripts/build-ghosttykit.sh"
    if checked_out != f"ghostty {pinned}":
        return (f"libghostty was built from {checked_out.removeprefix('ghostty ')}, not the pinned, unmodified "
                f"ghostty {pinned}; check out the pinned commit, drop local changes, and rebuild")
    return None


def asset_sha256(digest):
    algorithm, _, value = (digest or "").partition(":")
    if algorithm != "sha256" or not re.fullmatch(r"[0-9a-f]{64}", value):
        raise ReleaseError(f"GitHub gave no sha256 for the DMG (got {digest!r})")
    return value


def _sparkle(tag):
    return f"{{{SPARKLE_NS}}}{tag}"


def _build_number(item):
    element = item.find(_sparkle("version"))
    text = element.text if element is not None else None
    return int(text) if text and text.isdigit() else -1


def update_appcast(feed, version, build, url, length, signature, notes_url, history_url, minimum_system, now=None):
    """Returns the feed with this release added.

    Sparkle offers each user the newest entry whose build number is higher
    than theirs and whose minimum macOS they meet, so older entries stay in
    the feed: a user on an older macOS still finds the last release that runs
    there. The feed keeps the newest FEED_KEEP entries, and the newest entry
    for each minimum macOS.

    Sparkle shows notes from a Markdown link in a native text view, but any
    other link as a whole web page, so notes_url names the Markdown."""
    ET.register_namespace("sparkle", SPARKLE_NS)
    if feed is None:
        root = ET.Element("rss", {"version": "2.0"})
        ET.SubElement(ET.SubElement(root, "channel"), "title").text = "Flow"
    else:
        root = ET.fromstring(feed)
    channel = root.find("channel")

    # The feed only holds published releases, so an entry with this build
    # number is another version built from the same commit. Sparkle would
    # never offer it to users of that version, whose build is not lower.
    newest = max((_build_number(item) for item in channel.findall("item")), default=-1)
    if build <= newest:
        raise ReleaseError(f"build {build} is not newer than the feed's newest build {newest}; "
                           "release from a newer commit")

    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = f"Flow {version}"
    ET.SubElement(item, "pubDate").text = format_datetime(now or datetime.now(timezone.utc))
    ET.SubElement(item, _sparkle("version")).text = str(build)
    ET.SubElement(item, _sparkle("shortVersionString")).text = version
    ET.SubElement(item, _sparkle("minimumSystemVersion")).text = minimum_system
    ET.SubElement(item, _sparkle("releaseNotesLink")).text = notes_url
    ET.SubElement(item, _sparkle("fullReleaseNotesLink")).text = history_url
    ET.SubElement(item, "enclosure", {
        "url": url,
        "length": str(length),
        "type": "application/octet-stream",
        _sparkle("edSignature"): signature,
    })

    for stale in stale_items(channel.findall("item")):
        channel.remove(stale)

    ET.indent(root)
    return ET.tostring(root, encoding="utf-8", xml_declaration=True)


def stale_items(items):
    """The entries past the newest FEED_KEEP, except the newest for each
    minimum macOS, which is the last release people on that macOS can get.
    Newest means the highest build, as Sparkle reads it."""
    newest_first = sorted(items, key=_build_number, reverse=True)
    kept_per_system = {}
    for item in newest_first:
        kept_per_system.setdefault(_minimum_system(item), item)
    keep = set(map(id, newest_first[:FEED_KEEP])) | set(map(id, kept_per_system.values()))
    return [item for item in newest_first if id(item) not in keep]


def _minimum_system(item):
    element = item.find(_sparkle("minimumSystemVersion"))
    return element.text if element is not None else None


# --- Steps ---


class Release:
    def __init__(self, version):
        self.version = version
        self.tag = f"v{version}"
        self.dmg = DIST / f"Flow-{version}.dmg"
        self.appcast = DIST / "appcast.xml"
        self.state_file = DIST / "release.json"
        self.notes_url = f"{CHANGELOG}{version}.md"
        self.page_url = f"{CHANGELOG}{version}/"
        # Updates are read from the latest release's feed, and GitHub never
        # counts a pre-release as latest, so a candidate reaches only the
        # people who download it.
        self.prerelease = is_prerelease(version)

    def state(self):
        try:
            return json.loads(self.state_file.read_text())
        except (OSError, json.JSONDecodeError):
            return None

    def save_state(self, **fields):
        self.state_file.write_text(json.dumps({**(self.state() or {}), **fields}, indent=2) + "\n")

    def notes_published(self):
        return succeeds("curl", "--silent", "--fail", "--head", "--max-time", "10", self.notes_url)

    def release_exists(self):
        return succeeds("gh", "release", "view", self.tag, "--repo", REPO)

    def tag_commit(self):
        result = run("git", "rev-parse", "-q", "--verify", f"refs/tags/{self.tag}^{{commit}}", check=False, capture=True)
        return result.stdout.strip() if result.returncode == 0 else None

    def head(self):
        return output("git", "rev-parse", "HEAD")

    def previous_feed(self):
        """Only a repository with no releases at all starts a new feed. Once a
        release exists its feed must download, or older versions, and the
        users on older macOS they serve, would drop out of the feed."""
        releases = run("gh", "release", "list", "--repo", REPO, "--limit", "1", capture=True, check=False)
        if releases.returncode != 0:
            raise ReleaseError("could not list releases on GitHub")
        if not releases.stdout.strip():
            print("no releases yet; starting a new feed")
            return None
        previous = DIST / "appcast-previous.xml"
        previous.unlink(missing_ok=True)
        try:
            run("gh", "release", "download", "--repo", REPO, "--pattern", "appcast.xml", "--output", previous, quiet=True)
        except ReleaseError as error:
            raise ReleaseError(f"could not download the published appcast.xml: {error}")
        feed = previous.read_bytes()
        previous.unlink()
        return feed

    def prepare_tag(self):
        commit = self.tag_commit()
        pushed = commit is not None and succeeds("git", "ls-remote", "--exit-code", "--tags", "origin", f"refs/tags/{self.tag}")
        action = tag_action(self.tag, commit, self.head(), pushed)
        if action == "create":
            run("git", "tag", "-a", self.tag, "-m", f"Flow {self.version}")
            print(f"tagged HEAD as {self.tag} (local only until --publish)")
        elif action == "move":
            run("git", "tag", "-f", "-a", self.tag, "-m", f"Flow {self.version}", quiet=True)
            print(f"moved the unpublished tag {self.tag} to HEAD")

    def require_clean_tree(self):
        if output("git", "status", "--porcelain"):
            raise ReleaseError("commit or stash your changes first")

    def check(self):
        step("Checking the tree and tools")
        self.require_clean_tree()
        identity = developer_id(output("security", "find-identity", "-v", "-p", "codesigning"), TEAM)
        if not identity:
            raise ReleaseError(f"no Developer ID Application certificate for team {TEAM}")
        if not shutil.which("create-dmg"):
            raise ReleaseError("create-dmg not found (npm install --global create-dmg)")
        if not shutil.which("gh"):
            raise ReleaseError("gh not found")
        if not shutil.which("xcodegen"):
            raise ReleaseError("xcodegen not found (brew install xcodegen)")
        try:
            run("xcrun", "notarytool", "history", "--keychain-profile", NOTARY_PROFILE, quiet=True)
        except ReleaseError as error:
            raise ReleaseError(f"notarytool profile {NOTARY_PROFILE} is missing or unusable: {error}")
        if self.release_exists():
            raise ReleaseError(f"release {self.tag} already exists on GitHub; published releases are never replaced")
        stamp = ROOT / "Vendor" / "GhosttyKit.stamp"
        problem = ghosttykit_problem(
            stamp.read_text().strip() if stamp.exists() else None,
            output(ROOT / "scripts" / "ghosttykit-stamp.sh"),
            output("git", "rev-parse", "HEAD:Vendor/ghostty"))
        if problem:
            raise ReleaseError(problem)
        step("Running the tests")
        # The app's tests and these scripts' own, as scripts/check.sh runs them.
        run(ROOT / "scripts" / "check.sh")
        # The tests take minutes, and the build and tag are of what is
        # committed.
        self.require_clean_tree()
        self.prepare_tag()
        print(f"signing as: {identity}")
        return identity

    def build(self):
        step("Building Release")
        shutil.rmtree(BUILD, ignore_errors=True)
        shutil.rmtree(DIST, ignore_errors=True)
        DIST.mkdir(parents=True)
        run("xcodegen", "generate", "--quiet")
        # A release candidate replaces the installed Flow, so its own icon
        # shows that a pre-release is running.
        icon = "AppIcon-RC" if self.prerelease else "AppIcon"
        run("xcodebuild", "-scheme", "flow", "-configuration", "Release", "-derivedDataPath", BUILD,
            f"ASSETCATALOG_COMPILER_APPICON_NAME={icon}", "build", "-quiet")
        plist = APP / "Contents" / "Info.plist"
        built = output("/usr/libexec/PlistBuddy", "-c", "Print :CFBundleShortVersionString", plist)
        number = output("/usr/libexec/PlistBuddy", "-c", "Print :CFBundleVersion", plist)
        if built != self.version:
            raise ReleaseError(f"the app says {built}, expected {self.version}")
        # The feed's entry names the minimum macOS, and keeps the last
        # release for each.
        minimum = output("/usr/libexec/PlistBuddy", "-c", "Print :LSMinimumSystemVersion", plist)
        if minimum != MINIMUM_SYSTEM:
            raise ReleaseError(f"the app needs macOS {minimum}, but MINIMUM_SYSTEM says {MINIMUM_SYSTEM}; make them agree")
        print(f"Flow {built} ({number})")
        return int(number)

    def sign(self, identity):
        step("Signing")

        def sign(*args):
            run("codesign", "--force", "--sign", identity, "--options", "runtime", "--timestamp", *args)

        # Xcode signs Sparkle's outer framework but leaves the helpers inside
        # it ad-hoc, which notarization rejects. They are signed innermost
        # first, then the framework, then the app.
        sparkle = APP / "Contents" / "Frameworks" / "Sparkle.framework"
        sign(sparkle / "Versions/B/XPCServices/Installer.xpc")
        sign("--preserve-metadata=entitlements", sparkle / "Versions/B/XPCServices/Downloader.xpc")
        sign(sparkle / "Versions/B/Autoupdate")
        sign(sparkle / "Versions/B/Updater.app")
        sign(sparkle)
        sign(APP / "Contents" / "Helpers" / "flw")
        sign("--entitlements", ROOT / "Resources" / "Flow.entitlements", APP)
        run("codesign", "--verify", "--deep", "--strict", APP)
        entitlements = run("codesign", "-d", "--entitlements", "-", APP, quiet=True).stdout
        if "get-task-allow" in entitlements:
            raise ReleaseError("the app carries get-task-allow, which notarization rejects")

    def package(self, identity):
        step("Packaging")
        run("create-dmg", APP, DIST, "--overwrite", f"--identity={identity}", quiet=True)
        (DIST / f"Flow {self.version}.dmg").rename(self.dmg)
        print(self.dmg)

    def notarize(self, wait):
        """The submission id is saved before waiting, so a wait cut short by
        sleep or a lost connection resumes on the next run; Apple carries on
        with the submission either way. Without waiting, Apple is asked once
        and False means it is still working."""
        step("Notarizing (usually minutes, but a new account's first uploads can take hours)")
        submission = (self.state() or {}).get("submission")
        if submission:
            print(f"resuming submission {submission}")
        else:
            submitted = run("xcrun", "notarytool", "submit", self.dmg, "--keychain-profile", NOTARY_PROFILE,
                            "--output-format", "json", capture=True, check=False)
            submission = notarization_result(submitted.stdout)[1]
            if not submission:
                raise ReleaseError("notarytool did not accept the upload")
            self.save_state(submission=submission)
            print(f"submitted {submission}")
        if wait:
            print(f"waiting for Apple; if this stops, rerun: uv run scripts/release.py {self.version}")
        answer = run("xcrun", "notarytool", "wait" if wait else "info", submission,
                     "--keychain-profile", NOTARY_PROFILE, "--output-format", "json", capture=True, check=False)
        report = DIST / "notarization.json"
        report.write_text(answer.stdout)
        status = notarization_result(answer.stdout)[0]
        if status == "In Progress" and not wait:
            return False
        if status == "unknown":
            raise ReleaseError(f"lost track of submission {submission} while waiting; "
                               f"rerun uv run scripts/release.py {self.version} to keep waiting")
        if status != "Accepted":
            log = DIST / "notarization-log.json"
            run("xcrun", "notarytool", "log", submission, "--keychain-profile", NOTARY_PROFILE, log, check=False)
            self.state_file.unlink(missing_ok=True)
            raise ReleaseError(f"notarization {status}; see {report} and {log}")
        run("xcrun", "stapler", "staple", self.dmg)
        run("spctl", "--assess", "--type", "open", "--context", "context:primary-signature", self.dmg)
        print("notarized and stapled")
        return True

    def write_feed(self, build_number):
        step("Updating the Sparkle feed")
        sign_update = BUILD / "SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update"
        signature, length = parse_sign_update(output(sign_update, self.dmg))
        self.appcast.write_bytes(update_appcast(
            self.previous_feed(),
            version=self.version,
            build=build_number,
            url=f"https://github.com/{REPO}/releases/download/{self.tag}/{self.dmg.name}",
            length=length,
            signature=signature,
            notes_url=self.notes_url,
            history_url=CHANGELOG,
            minimum_system=MINIMUM_SYSTEM,
        ))
        print(self.appcast)

    def make(self, wait=True):
        state = self.state()
        if can_resume(state, self.version, self.tag_commit()) and self.dmg.exists():
            if self.release_exists():
                raise ReleaseError(f"release {self.tag} already exists on GitHub")
            step(f"Resuming the {self.version} build from {state['commit'][:10]}")
            build_number = state["build"]
        else:
            identity = self.check()
            build_number = self.build()
            self.sign(identity)
            self.package(identity)
            self.save_state(version=self.version, commit=self.tag_commit(), build=build_number)
        if not self.notarize(wait):
            step(f"Apple is still notarizing. Check again with: uv run scripts/release.py {self.version} --no-wait")
            return
        if not self.prerelease:
            self.write_feed(build_number)
        step(f"Done. Review dist/, then run: uv run scripts/release.py {self.version} --publish")

    def can_push_to_tap(self):
        result = run("gh", "api", f"repos/{TAP}", "--jq", ".permissions.push", capture=True, check=False)
        return result.stdout.strip() == "true"

    def published_cask(self):
        """The cask's text and blob sha in the tap, or (None, None) before the
        first release that has one."""
        result = subprocess.run(["gh", "api", f"repos/{TAP}/contents/{CASK_PATH}"],
                                cwd=ROOT, text=True, capture_output=True)
        if result.returncode != 0:
            if "HTTP 404" in result.stderr:
                return None, None
            raise ReleaseError(f"could not read {CASK_PATH} from {TAP}: {result.stderr.strip()}")
        try:
            data = json.loads(result.stdout)
            return base64.b64decode(data["content"]).decode(), data["sha"]
        except (ValueError, KeyError, TypeError) as error:
            raise ReleaseError(f"could not read {CASK_PATH} from {TAP}: {error!r}")

    def published_sha256(self):
        """GitHub hashes the DMG as it is uploaded, so this is the checksum of
        exactly what Homebrew will download."""
        result = run("gh", "api", f"repos/{REPO}/releases/tags/{self.tag}",
                     "--jq", f'.assets[] | select(.name == "{self.dmg.name}") | .digest',
                     capture=True, check=False)
        if result.returncode != 0:
            raise ReleaseError(f"could not read the assets of {self.tag}")
        return asset_sha256(result.stdout.strip())

    def update_tap(self):
        step(f"Pointing the Homebrew cask at {self.tag}")
        text = cask(self.version, self.published_sha256())
        published, blob = self.published_cask()
        if published == text:
            print(f"{TAP} already has {self.version}")
            return
        body = {"message": f"flowterm {self.version}", "content": base64.b64encode(text.encode()).decode()}
        if blob:
            body["sha"] = blob
        result = subprocess.run(["gh", "api", "--method", "PUT", f"repos/{TAP}/contents/{CASK_PATH}", "--input", "-"],
                                cwd=ROOT, text=True, input=json.dumps(body), capture_output=True)
        if result.returncode != 0:
            raise ReleaseError(f"could not write {CASK_PATH} to {TAP}: {result.stderr.strip()}")
        print(f"https://github.com/{TAP}/blob/HEAD/{CASK_PATH}")

    def tap(self):
        if self.prerelease:
            raise ReleaseError("release candidates are never offered through Homebrew")
        if not self.release_exists():
            raise ReleaseError(f"publish {self.tag} first")
        if not self.can_push_to_tap():
            raise ReleaseError(f"gh cannot push to {TAP}")
        self.update_tap()

    def publish(self):
        step(f"Publishing {self.tag}")
        if not (self.dmg.exists() and (self.prerelease or self.appcast.exists())):
            raise ReleaseError(f"build the release first: uv run scripts/release.py {self.version}")
        if self.release_exists():
            raise ReleaseError(f"release {self.tag} already exists on GitHub")
        tag_commit = self.tag_commit()
        if not can_resume(self.state(), self.version, tag_commit):
            raise ReleaseError(f"dist/ was not built from {self.tag}; build the release again")
        if not succeeds("git", "merge-base", "--is-ancestor", tag_commit, "HEAD"):
            raise ReleaseError(f"{self.tag} is not on the current branch")
        if not succeeds("xcrun", "stapler", "validate", self.dmg):
            raise ReleaseError(f"{self.dmg} is not notarized")
        # Every update dialog loads the notes, and shows an error without them.
        if not self.prerelease and not self.notes_published():
            raise ReleaseError(f"{self.notes_url} is not live; deploy the changelog entry first")
        if not self.prerelease and not self.can_push_to_tap():
            raise ReleaseError(f"gh cannot push to {TAP}")
        branch = output("git", "branch", "--show-current")
        if not branch:
            raise ReleaseError("check out the branch being released")
        run("git", "push", "origin", branch, self.tag)
        if self.prerelease:
            run("gh", "release", "create", self.tag, self.dmg, "--prerelease", "--repo", REPO,
                "--title", f"Flow {self.version}", "--notes", "A release candidate for testing. It is not offered as an update.")
        else:
            run("gh", "release", "create", self.tag, self.dmg, self.appcast, "--repo", REPO,
                "--title", f"Flow {self.version}", "--notes", f"Release notes: {self.page_url}")
        print(f"published https://github.com/{REPO}/releases/tag/{self.tag}")
        if not self.prerelease:
            try:
                self.update_tap()
            except ReleaseError as error:
                raise ReleaseError(f"{self.tag} is published, but the cask was not updated ({error}); "
                                   f"retry with: uv run scripts/release.py {self.version} --tap")


def main():
    parser = argparse.ArgumentParser(description="Build, or publish, a Flow release.")
    parser.add_argument("version", help="X.Y.Z, or X.Y.Z-rc.N for a release candidate")
    action = parser.add_mutually_exclusive_group()
    action.add_argument("--publish", action="store_true", help="publish the release already built in dist/")
    action.add_argument("--tap", action="store_true", help="point the Homebrew cask at the published release")
    action.add_argument("--no-wait", action="store_true", help="return while Apple is still notarizing")
    args = parser.parse_args()
    if not VERSION.fullmatch(args.version):
        parser.error("version must be X.Y.Z or X.Y.Z-rc.N")

    os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
    sys.stdout.reconfigure(line_buffering=True)
    release = Release(args.version)
    try:
        if args.publish:
            release.publish()
        elif args.tap:
            release.tap()
        else:
            release.make(wait=not args.no_wait)
    except ReleaseError as error:
        sys.exit(f"error: {error}")


if __name__ == "__main__":
    main()
