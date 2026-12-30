# Flow

Run several terminals side by side in one macOS window. Press ⌘D to split right, ⇧⌘D to split down, or ⌘Return to split along the longer side. A new pane inherits the current shell’s working directory when the shell reports it.

Drag a divider to resize panes. Click a pane or press ⌥⌘ and an arrow key to move focus. Press ⇧⌘Return to zoom the focused pane or restore the layout. ⌘W closes the focused pane. Choose Help → Keyboard Shortcuts for the full list.

Any program can report its status in its pane’s title with OSC 7501. For example, run these commands in Flow, one at a time.

```sh
printf '\033]7501;state=working:app=build:progress=35\007'
printf '\033]7501;state=blocked:app=build:kind=permission\007'
printf '\033]7501;state=clear\007'
```

A report replaces the record with the same ID. Clearing an ID removes its descendants too. A clear without an ID removes all records in that terminal. Flow keeps up to 256 records per terminal and shows the latest blocked record first. Programs that never send OSC 7501 keep their usual pane title.

Hold ⌘ over a link or path to preview its destination. ⌘-click to open it in the default app or Finder. For relative paths such as `./README.md`, the shell needs to report its working directory. Flow uses Ghostty’s rules to block executable files and ask before opening custom URL schemes.

Drag files or folders from Finder onto the terminal to paste their full paths. Flow escapes shell characters and preserves the order of multiple items. Drops use the same paste protection as ⌘V.

## Build and test

Use macOS 26 or newer, Xcode with the Metal toolchain, Zig 0.17.1, XcodeGen, and uv. The debug build targets your Mac’s architecture. Run from the repository root.

```sh
git submodule update --init Vendor/ghostty
scripts/check.sh
env -i /usr/bin/open ".build/Xcode/Build/Products/Debug/Flow Debug.app"
```

If Xcode reports a missing Metal toolchain, install it with `xcodebuild -downloadComponent MetalToolchain`. The first build also downloads Ghostty’s dependencies. The test suite starts a real embedded shell to check status delivery and both forms of the capability query.

## What runs the terminal

GhosttyKit owns the shell, PTY, terminal state, font engine, Metal renderer, and input encoding. Flow hosts the surface in AppKit and lets Ghostty set the shell environment, including `TERM_PROGRAM=ghostty` and its own version. Flow bundles Ghostty’s terminfo, shell integration, and themes and uses Ghostty’s defaults except for [shortcuts for unavailable actions](Resources/Shortcuts.ghostty). Programs that enable the Kitty keyboard protocol can receive those keys. Flow does not load a personal Ghostty config or install agent hooks.

Flow uses Ghostty’s split tree for pane layout, focus, resizing and zoom. The build makes the tree’s serialization conditional because live Flow views don’t support restoration. The window uses a fixed macOS material behind opaque terminals.

Each terminal tracks its own title, OSC 7501 status, progress and latest unread notification. Focusing it clears its unread notification. Flow does not yet deliver notifications to macOS Notification Center.

The build exports the pinned Ghostty commit into `.build` and applies two patches to that export.

- [OSC 7501](patches/ghostty-osc7501.patch) forwards Ghostty’s parsed reports through the surface mailbox. Ghostty answers queries on the PTY. Flow copies the callback data before the callback returns.
- [Notification limits](patches/ghostty-surface-notifications.patch) keeps Ghostty’s one-second rate limit and five-second repeat suppression per terminal. Simultaneous notifications from separate terminals can reach Flow independently.

A change to the pin or either patch selects a fresh export. To force a clean rebuild, remove `.build` and the generated `flow.xcodeproj`, then run `scripts/check.sh` again. The submodule stays untouched.
