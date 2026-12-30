<p align="center">
  <img src="assets/icon.svg" width="96" height="96" alt="Flow icon">
</p>

<h1 align="center">Flow</h1>

<p align="center">A calmer, more productive terminal.</p>

<p align="center">
  <a href="https://getflowterm.app">Website</a>
  ·
  <a href="https://github.com/thetinygoat/flow/releases/latest">Download</a>
  ·
  <a href="https://getflowterm.app/docs/getting-started/">Docs</a>
  ·
  <a href="https://getflowterm.app/changelog/">Changelog</a>
</p>

Flow is a free, open-source macOS terminal built on Ghostty, for AI coding agents. Run a fleet of agents or just a shell. Flow stays deliberately minimal and simple, with no accounts.

![Flow with Claude Code and OpenCode side by side in split panes, the switcher open to go to any tab or pane, and workspaces with their paths and git branches in the sidebar](assets/screenshot.png)

## Why Flow?

**Native and fast.** Flow is a Swift and AppKit app powered by libghostty. There is no Electron and no web view.

**Made for agents.** Flow shows what Claude Code, Codex and OpenCode are doing in each workspace, and tells you when one finishes or needs you. See [Agents](#agents).

**Private and simple.** No account, and Flow never sends what you type or run. It sends anonymous usage telemetry, which [you can turn off](#telemetry).

## Install

The latest release needs macOS 14 or later.

With [Homebrew](https://brew.sh):

```sh
brew install --cask thetinygoat/tap/flowterm
```

Or by hand:

1. Download the latest `.dmg` from [releases](https://github.com/thetinygoat/flow/releases/latest).
2. Open it and drag Flow into Applications.
3. Open Flow.

Flow updates itself.

## Getting around

Each project gets its own workspace in the sidebar, with its own tabs and split panes. A workspace is named after the git repository it's in, with its path and branch underneath. Flow reopens everything as you left it.

After a relaunch, restored terminals start when you first view them. Once started, they keep running when you switch to another tab or workspace.

Drag workspaces up or down in the sidebar to reorder them. Flow remembers their order when you reopen it.

| Shortcut                              | Action           |
| ------------------------------------- | ---------------- |
| <kbd>⌘</kbd><kbd>N</kbd>              | New workspace    |
| <kbd>⌘</kbd><kbd>T</kbd>              | New tab          |
| <kbd>⌘</kbd><kbd>D</kbd>              | Split right      |
| <kbd>⌘</kbd><kbd>1</kbd>–<kbd>9</kbd> | Switch workspace |
| <kbd>⌘</kbd><kbd>,</kbd>              | Settings         |

Click the <kbd>?</kbd> button in the title bar to see every shortcut. The [docs](https://getflowterm.app/docs/keyboard-shortcuts/) list them too.

## Agents

Run `claude`, `codex` or `opencode` in a Flow terminal and the workspace shows what it is doing:

| Dot            | Meaning                                              |
| -------------- | ---------------------------------------------------- |
| Blue, pulsing  | The agent is working                                 |
| Yellow         | The agent is waiting for you                         |
| Green          | A turn finished while you were looking elsewhere     |

Looking at the terminal clears the green dot. A terminal you are not looking at also gets a macOS notification, which focuses it when clicked, and a sound: one when an agent needs you, another when it finishes. Pick the sounds, or turn them and the notifications off, in **Settings › Notifications**.

Flow does this through the agents' own hooks and plugins, added to each launch and nothing else. It never writes to `~/.claude`, `~/.codex` or `~/.config/opencode`, and an agent started outside Flow behaves exactly as before. There is nothing to set up for fish and zsh. Two things need a step from you:

**Bash.** Flow cannot add itself to bash. Put this at the end of `~/.bashrc` or `~/.bash_profile`:

```bash
[ -n "$FLOW_FLW" ] && source "${FLOW_FLW%/*}/../Resources/shell-integration/bash/flow.bash"
```

**Codex.** Codex runs a hook only after you have reviewed it. The first time you start `codex` in Flow, run `/hooks` inside it and trust the Flow hooks. Codex remembers your answer, and asks again only if Flow moves to a different location or an update changes its hooks.

To run an agent without Flow's hooks for one session, start it with `FLOW_AGENTS_DISABLED=1`.

## Configuration

Choose **Flow › Settings…** (<kbd>⌘</kbd><kbd>,</kbd>) to pick the shell, a theme for light mode and one for dark mode, the font, cursor, window opacity and blur, and agent sounds. The sidebar and title bar follow the theme, so a dark theme gets a dark sidebar even in light mode.

Settings writes to `~/.config/flow/config`, a plain text file in Ghostty's format that you can also edit by hand. The first time Flow opens, it copies your Ghostty config into this file, so your fonts, theme and keybindings carry over. After that, Flow reads only its own file. Settings changes only the lines it needs to and keeps your comments. **Settings › Advanced** opens the file in your editor and lists any problems in it. See [Configuration](https://getflowterm.app/docs/configuration/) for more.

Flow aims to support every Ghostty setting, but some don't work in Flow yet. If a setting you rely on has no effect, [open an issue](https://github.com/thetinygoat/flow/issues/new).

## Telemetry

Flow sends anonymous usage telemetry the first time each day, week and month (UTC) that it becomes the active app, or that the screen wakes with Flow in front. It includes the Flow version, the macOS version and the week you installed Flow. Flow never sends what you type, commands, output, file paths or repository names. [Telemetry](https://getflowterm.app/docs/telemetry/) lists the exact data.

To turn it off, open **Settings › Miscellaneous** and turn off **Send anonymous usage telemetry**, or add `telemetry = false` to the config file and choose **Flow › Reload Configuration** (<kbd>⇧</kbd><kbd>⌘</kbd><kbd>,</kbd>). A change to the file applies after a reload or relaunch.

## FAQ

**Is Flow free?**
Yes. Flow is free and open source under the [MIT License](LICENSE).

**How is Flow different from Ghostty?**
Flow is a Swift and AppKit app powered by libghostty, Ghostty's terminal library. It adds a sidebar of workspaces, one per project, with tabs and split panes, and shows what Claude Code, Codex and OpenCode are doing. Flow reads a config file in Ghostty's format. The first time it opens, it copies your Ghostty config. Some Ghostty settings do not work in Flow yet.

**Do I need Ghostty installed?**
No. Flow includes libghostty. If you use Ghostty, Flow copies your config the first time it opens.

**Which coding agents does Flow support?**
Claude Code, Codex and OpenCode. Flow shows what each agent is doing in its workspace, and tells you when one finishes or needs you.

**Does Flow change my agent settings?**
No. Flow adds its hooks to each launch. It never writes to `~/.claude`, `~/.codex` or `~/.config/opencode`.

**Which macOS versions does Flow support?**
The latest release needs macOS 14 or later. Building Flow from this branch needs macOS 26 or later.

**Does Flow need an account?**
No. Flow never sends what you type or run. It sends anonymous usage telemetry, which [you can turn off](#telemetry).

## Related tools

- [Gossip](https://thetinygoat.dev/gossip/): a message board that lets Claude Code, Codex and OpenCode talk to each other across sessions and machines.
- [Octal](https://thetinygoat.dev/octal/): a Mac menu bar app that keeps a Mac awake with the lid closed, so agents and builds keep running.

## Build from source

Building from this branch needs macOS 26 or later. You need Xcode 27, Zig 0.17 and xcodegen (`brew install zig xcodegen`).

```sh
git clone --recursive https://github.com/thetinygoat/flow.git && cd flow
./scripts/build-ghosttykit.sh   # builds libghostty, slow, only needed once
xcodegen generate               # writes flow.xcodeproj and Resources/Info.plist from project.yml
open flow.xcodeproj
```

To build without opening Xcode, run `xcodebuild -scheme flow -configuration Debug build`.

`Vendor/ghostty` is a git submodule pinned to Ghostty's latest stable release. A release is built only from that commit, unmodified.

### Tests

```sh
xcodebuild test -scheme flow -destination 'platform=macOS'
```

The tests cover the models and terminal lifecycle without launching the app.

### Layout

| Directory            | Contents                                                                                         |
| -------------------- | ------------------------------------------------------------------------------------------------ |
| `Sources/Ghostty/`   | The wrapper around libghostty's C API, with the runtime, config, input and terminal view         |
| `Sources/Workspace/` | The workspace, tab and pane model. It's generic over `PaneLeaf`, so tests run without terminals. |
| `Sources/Agent/`     | Each terminal's agent status, its notifications and sounds, and the socket agents report to      |
| `Sources/Settings/`  | The Settings window and the reader and writer for Flow's config file                             |
| `Sources/UI/`        | The AppKit window, with the sidebar on the left and terminals on the right                       |
| `Tests/`             | Unit tests for the model                                                                         |

`Vendor/GhosttyKit.xcframework` and `Vendor/GhosttyResources` are build outputs and aren't committed.

## License

Flow is released under the [MIT License](LICENSE). Third-party licenses are in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
