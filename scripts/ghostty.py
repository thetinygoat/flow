"""Build GhosttyKit from the committed pin, never from a modified working tree."""

from hashlib import sha256
import os
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
VENDOR = ROOT / "Vendor/ghostty"
PATCH = ROOT / "patches/ghostty-osc7501.patch"
BUILD = ROOT / ".build"


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()


def prepare():
    pin = git("rev-parse", "HEAD:Vendor/ghostty")
    if not (VENDOR / "build.zig").exists() or git("-C", VENDOR, "rev-parse", "HEAD") != pin:
        raise SystemExit("Run git submodule update --init Vendor/ghostty to match the Flow pin.")
    digest = sha256(PATCH.read_bytes()).hexdigest()[:16]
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
            subprocess.run(["git", "apply", "--no-index", PATCH], cwd=tree, env=env, check=True)
            if "GHOSTTY_ACTION_PROGRAM_STATUS" not in (tree / "include/ghostty.h").read_text():
                raise SystemExit("Ghostty patch was not applied")
            tree.rename(source)
    return source


def main():
    BUILD.mkdir(exist_ok=True)
    source = prepare()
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
