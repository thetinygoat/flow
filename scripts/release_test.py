#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""uv run scripts/release_test.py"""

import unittest
import xml.etree.ElementTree as ET
from datetime import datetime, timedelta, timezone

from release import (
    asset_sha256,
    FEED_KEEP,
    ghosttykit_problem,
    run,
    SPARKLE_NS,
    VERSION,
    ReleaseError,
    is_prerelease,
    can_resume,
    cask,
    developer_id,
    notarization_result,
    parse_sign_update,
    tag_action,
    update_appcast,
)

START = datetime(2026, 1, 1, tzinfo=timezone.utc)


def add(feed, build, version=None, now=START, signature="sig", minimum_system="14.0"):
    return update_appcast(
        feed,
        version=version or f"0.{build}.0",
        build=build,
        url=f"https://example.com/{build}.dmg",
        length=100,
        signature=signature,
        notes_url=f"https://getflowterm.app/changelog/{build}.md",
        history_url="https://getflowterm.app/changelog/",
        minimum_system=minimum_system,
        now=now,
    )


def builds(feed):
    return [int(item.find(f"{{{SPARKLE_NS}}}version").text) for item in ET.fromstring(feed).iter("item")]


class TagTests(unittest.TestCase):
    def test_creates_a_missing_tag(self):
        self.assertEqual(tag_action("v0.1.0", None, "abc", pushed=False), "create")

    def test_keeps_a_tag_at_head(self):
        self.assertEqual(tag_action("v0.1.0", "abc", "abc", pushed=True), "keep")

    def test_moves_an_unpushed_tag_to_head(self):
        self.assertEqual(tag_action("v0.1.0", "old", "abc", pushed=False), "move")

    def test_never_moves_a_pushed_tag(self):
        with self.assertRaisesRegex(ReleaseError, "v0.1.0 is already pushed"):
            tag_action("v0.1.0", "old", "abc", pushed=True)


class VersionTests(unittest.TestCase):
    def test_accepts_releases_and_candidates(self):
        for version in ["0.1.0", "10.2.33", "0.1.1-rc.1", "1.0.0-rc.12"]:
            self.assertTrue(VERSION.fullmatch(version), version)
        for version in ["0.1", "v0.1.0", "0.1.1-rc", "0.1.1-beta.1", "0.1.1-rc.1x"]:
            self.assertFalse(VERSION.fullmatch(version), version)

    def test_candidates_are_prereleases(self):
        self.assertTrue(is_prerelease("0.1.1-rc.1"))
        self.assertFalse(is_prerelease("0.1.1"))


class ResumeTests(unittest.TestCase):
    STATE = {"version": "0.1.0", "commit": "abc", "build": 42, "submission": "id"}

    def test_resumes_the_build_of_the_tagged_commit(self):
        self.assertTrue(can_resume(self.STATE, "0.1.0", "abc"))

    def test_rebuilds_when_anything_differs(self):
        self.assertFalse(can_resume(None, "0.1.0", "abc"))
        self.assertFalse(can_resume(self.STATE, "0.1.1", "abc"))
        self.assertFalse(can_resume(self.STATE, "0.1.0", "moved"))
        self.assertFalse(can_resume(self.STATE, "0.1.0", None))


class NotarizationTests(unittest.TestCase):
    def test_reads_status_and_id(self):
        self.assertEqual(notarization_result('{"id": "123", "status": "Invalid"}'), ("Invalid", "123"))

    def test_unreadable_output_is_unknown(self):
        for text in ["", "Error: network", "[]", "{}"]:
            with self.subTest(text=text):
                self.assertEqual(notarization_result(text)[0], "unknown")


class ToolOutputTests(unittest.TestCase):
    def test_sign_update(self):
        text = 'sparkle:edSignature="ab+/cd==" length="4096"\n'
        self.assertEqual(parse_sign_update(text), ("ab+/cd==", 4096))

    def test_sign_update_without_signature(self):
        with self.assertRaises(ReleaseError):
            parse_sign_update("error: no key in keychain")

    def test_developer_id_for_the_team(self):
        text = '''  1) AAA "Apple Development: Someone (ZZZ)"
  2) BBB "Developer ID Application: Someone (OTHERTEAM)"
  3) CCC "Developer ID Application: Someone (DP5STKBRSS)"
     3 valid identities found'''
        self.assertEqual(developer_id(text, "DP5STKBRSS"), "Developer ID Application: Someone (DP5STKBRSS)")
        self.assertIsNone(developer_id(text, "NOPE"))


class AppcastTests(unittest.TestCase):
    def test_first_release_starts_a_feed(self):
        feed = add(None, 10, version="0.1.0")
        root = ET.fromstring(feed)
        item = root.find("channel/item")
        self.assertEqual(builds(feed), [10])
        self.assertEqual(item.find("title").text, "Flow 0.1.0")
        self.assertEqual(item.find(f"{{{SPARKLE_NS}}}minimumSystemVersion").text, "14.0")
        self.assertEqual(item.find("enclosure").get(f"{{{SPARKLE_NS}}}edSignature"), "sig")
        self.assertEqual(item.find(f"{{{SPARKLE_NS}}}releaseNotesLink").text, "https://getflowterm.app/changelog/10.md")
        self.assertEqual(item.find(f"{{{SPARKLE_NS}}}fullReleaseNotesLink").text, "https://getflowterm.app/changelog/")
        self.assertIn(b"xmlns:sparkle", feed)

    def test_later_release_keeps_older_entries(self):
        feed = add(add(None, 10), 20, now=START + timedelta(days=1))
        self.assertEqual(sorted(builds(feed)), [10, 20])

    def test_refuses_another_version_with_the_same_build(self):
        feed = add(None, 10, version="0.1.0")
        with self.assertRaisesRegex(ReleaseError, "not newer"):
            add(feed, 10, version="0.1.1")

    def test_refuses_an_older_build(self):
        with self.assertRaisesRegex(ReleaseError, "not newer"):
            add(add(None, 20), 10)

    def test_keeps_the_newest_entries(self):
        feed = None
        for n in range(FEED_KEEP + 3):
            feed = add(feed, n + 1, now=START + timedelta(days=n))
        self.assertEqual(sorted(builds(feed)), list(range(4, FEED_KEEP + 4)))

    def test_keeps_the_last_release_for_an_older_macos(self):
        feed = add(None, 1, now=START, minimum_system="15.0")
        for n in range(1, 20):
            feed = add(feed, n + 1, now=START + timedelta(days=n), minimum_system="26.0")
        self.assertEqual(sorted(builds(feed)), [1] + list(range(21 - FEED_KEEP, 21)))

    def test_keeps_only_the_newest_release_for_each_older_macos(self):
        feed = None
        for n in range(20):
            feed = add(feed, n + 1, now=START + timedelta(days=n), minimum_system="15.0" if n < 3 else "26.0")
        self.assertEqual(sorted(builds(feed)), [3] + list(range(21 - FEED_KEEP, 21)))

    def test_newest_means_the_highest_build(self):
        feed = None
        for n in range(20):
            feed = add(feed, n + 1, minimum_system="15.0" if n < 3 else "26.0")
        self.assertEqual(sorted(builds(feed)), [3] + list(range(21 - FEED_KEEP, 21)))


class GhosttyKitTests(unittest.TestCase):
    PINNED = "a" * 40

    def test_accepts_a_build_of_the_pinned_clean_commit(self):
        stamp = f"ghostty {self.PINNED}"
        self.assertIsNone(ghosttykit_problem(stamp, stamp, self.PINNED))

    def test_refuses_a_stale_or_missing_build(self):
        self.assertIn("out of date", ghosttykit_problem(None, f"ghostty {self.PINNED}", self.PINNED))
        self.assertIn("out of date", ghosttykit_problem(f"ghostty {'b' * 40}", f"ghostty {self.PINNED}", self.PINNED))

    def test_refuses_another_commit_or_local_changes(self):
        other = f"ghostty {'b' * 40}"
        self.assertIn("not the pinned", ghosttykit_problem(other, other, self.PINNED))
        dirty = f"ghostty {self.PINNED} dirty"
        self.assertIn("not the pinned", ghosttykit_problem(dirty, dirty, self.PINNED))


class RunTests(unittest.TestCase):
    def test_a_quiet_failure_shows_its_error_output(self):
        with self.assertRaises(ReleaseError) as caught:
            run("sh", "-c", "echo b''oom >&2; exit 3", quiet=True)
        self.assertTrue(str(caught.exception).endswith("\nboom"), str(caught.exception))

    def test_a_quiet_success_keeps_its_output_off_the_terminal(self):
        result = run("sh", "-c", "echo out; echo err >&2", quiet=True)
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "out\n", "err\n"))


class CaskTests(unittest.TestCase):
    def test_names_the_release_and_its_checksum(self):
        text = cask("0.5.0", "ab" * 32)
        self.assertIn('version "0.5.0"\n', text)
        self.assertIn(f'sha256 "{"ab" * 32}"\n', text)

    def test_leaves_the_download_url_to_homebrew(self):
        self.assertIn("/download/v#{version}/Flow-#{version}.dmg", cask("0.5.0", "ab" * 32))

    def test_lets_brew_upgrade_the_app(self):
        self.assertNotIn("auto_updates", cask("0.5.0", "ab" * 32))


class AssetDigestTests(unittest.TestCase):
    def test_reads_the_sha256(self):
        self.assertEqual(asset_sha256("sha256:" + "ab" * 32), "ab" * 32)

    def test_refuses_a_missing_or_other_digest(self):
        for digest in ["", "null", "sha512:" + "ab" * 64, "sha256:abc"]:
            with self.assertRaises(ReleaseError):
                asset_sha256(digest)


if __name__ == "__main__":
    unittest.main()
