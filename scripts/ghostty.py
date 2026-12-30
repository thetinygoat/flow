"""Build GhosttyKit from the committed pin, never from a modified working tree."""

from hashlib import sha256
import os
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
VENDOR = ROOT / "Vendor/ghostty"
PATCHES = (
    ROOT / "patches/ghostty-osc7501.patch",
    ROOT / "patches/ghostty-surface-notifications.patch",
)
BUILD = ROOT / ".build"


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()


def prepare():
    pin = git("rev-parse", "HEAD:Vendor/ghostty")
    if not (VENDOR / "build.zig").exists() or git("-C", VENDOR, "rev-parse", "HEAD") != pin:
        raise SystemExit("Run git submodule update --init Vendor/ghostty to match the Flow pin.")
    digest = sha256(b"\0".join(patch.read_bytes() for patch in PATCHES)).hexdigest()[:16]
    source = BUILD / f"ghostty-{pin[:12]}-{digest}"
    if not source.exists():
        with TemporaryDirectory(dir=BUILD) as folder:
            archive = Path(folder) / "src.tar"
            subprocess.run(["git", "archive", "-o", archive, pin], cwd=VENDOR, check=True)
            tree = Path(folder) / "source"
            tree.mkdir()
            subprocess.run(["tar", "-xf", archive], cwd=tree, check=True)
            # Prevent git apply from resolving paths relative to Flow's repository.
            env = dict(os.environ, GIT_CEILING_DIRECTORIES=folder)
            for patch in PATCHES:
                subprocess.run(["git", "apply", "--no-index", patch], cwd=tree, env=env, check=True)
            if "GHOSTTY_ACTION_PROGRAM_STATUS" not in (tree / "include/ghostty.h").read_text():
                raise SystemExit("Ghostty patch was not applied")
            tree.rename(source)
    return source


def adapt_swift(source, name, *changes):
    # Only adapt disposable copies. Fail on upstream changes that need review.
    path = source / "macos" / name
    text = path.read_text()
    for old, new in changes:
        if text.count(old) != 1:
            raise SystemExit(f"Review the Swift integration for {name} at this Ghostty pin.")
        text = text.replace(old, new)
    (BUILD / path.name).write_text(text)


def main():
    BUILD.mkdir(exist_ok=True)
    source = prepare()
    # The helpers and tests share a target in Flow, so there is no app module to import.
    for test in (
        "Tests/NSPasteboardTests.swift",
        "Tests/Ghostty/UntrustedURLTests.swift",
        "Tests/Ghostty/ShellTests.swift",
    ):
        adapt_swift(source, test, ("@testable import Ghostty\n", ""))
    # Live panes aren't serializable. Keep Ghostty's coding support conditional
    # so its own tests can still exercise the full tree with serializable views.
    adapt_swift(
        source, "Sources/Features/Splits/SplitTree.swift",
        ("NSView & Codable & Identifiable", "NSView & Identifiable"),
        ("indirect enum Node: Codable", "indirect enum Node"),
        ("struct Split: Equatable, Codable", "struct Split: Equatable"),
        ("extension SplitTree: Codable {", "extension SplitTree: Codable where ViewType: Codable {"),
        ("extension SplitTree.Node {\n    enum CodingKeys",
         "extension SplitTree.Node.Split: Codable where ViewType: Codable {}\n"
         "extension SplitTree.Node: Codable where ViewType: Codable {\n    enum CodingKeys"),
    )
    adapt_swift(
        source, "Tests/Splits/SplitTreeTests.swift",
        ("@testable import Ghostty\n", ""), ("struct SplitTreeTests {", "@MainActor struct SplitTreeTests {"),
    )
    # Flow computes the same display string off the main thread because file URLs resolve symlinks.
    adapt_swift(
        source, "Sources/Helpers/URLHoverBanner.swift", ("UntrustedURL(url).displayString", "url")
    )
    adapt_swift(
        source, "Sources/Helpers/UntrustedURLAlert.swift",
        ("Ghostty Blocked This Link", "Flow Blocked This Link"),
    )
    # Zig would otherwise label Ghostty with Flow's enclosing Git branch and commit.
    version = re.search(r'^    \.version = "([^"]+)"', (source / "build.zig.zon").read_text(), re.M)
    if not version:
        raise SystemExit("Missing Ghostty package version")
    subprocess.run([
        "zig", "build", "-Dapp-runtime=none", "-Demit-xcframework=true",
        "-Dxcframework-target=native", "-Demit-macos-app=false", "-Dsentry=false",
        f"-Dversion-string={version[1]}", "-Di18n=false", "-Doptimize=ReleaseFast",
    ], cwd=source, check=True)
    link = BUILD / "ghostty"
    if not link.is_symlink() or link.readlink() != Path(source.name):
        link.unlink(missing_ok=True)
        link.symlink_to(source.name, target_is_directory=True)


if __name__ == "__main__":
    main()
