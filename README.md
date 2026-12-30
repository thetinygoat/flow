# Flow

Open one macOS terminal and see what a running program needs in the window subtitle. Any program can report its status with OSC 7501. For example, run these commands in Flow, one at a time.

```sh
printf '\033]7501;state=working:app=build:progress=35\007'
printf '\033]7501;state=blocked:app=build:kind=permission\007'
printf '\033]7501;state=clear\007'
```

A report replaces the record with the same ID. Clearing an ID removes its descendants too. A clear without an ID removes all records. Flow keeps up to 256 records per terminal and shows the latest blocked record first. Programs that never send OSC 7501 leave the subtitle alone.

## Build and test

Use macOS 26 or newer, Xcode with the Metal toolchain, Zig 0.17.1, XcodeGen, and uv. The debug build targets your Mac’s architecture. Run from the repository root.

```sh
git submodule update --init Vendor/ghostty
scripts/check.sh
env -i /usr/bin/open ".build/Xcode/Build/Products/Debug/Flow Debug.app"
```

If Xcode reports a missing Metal toolchain, install it with `xcodebuild -downloadComponent MetalToolchain`. The first build also downloads Ghostty’s dependencies. The test suite starts a real embedded shell to check status delivery and both forms of the capability query.

## What runs the terminal

GhosttyKit owns the shell, PTY, terminal state, font engine, Metal renderer, and input encoding. Flow hosts the surface in AppKit and sets `TERM_PROGRAM=Flow` for its child. It bundles Ghostty’s terminfo, shell integration, and themes and starts with Ghostty’s defaults. It does not load a personal Ghostty config or install agent hooks.

The build exports the pinned Ghostty commit into `.build` and applies [the OSC 7501 patch](patches/ghostty-osc7501.patch) to that export. The patch forwards Ghostty’s existing parsed reports through the surface mailbox to an embedded action. Ghostty answers queries on the PTY. Flow copies the callback data before the callback returns.

A change to the pin or patch selects a fresh export. To force a clean rebuild, remove `.build` and the generated `flow.xcodeproj`, then run `scripts/check.sh` again. The submodule stays untouched.
