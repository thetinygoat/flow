# guidelines

1. if a code comment explains how instead of why its unncessary, your code is too complicated, delete the comment and make the code better
2. Do not refer to local files and folders in you code comments for example, the comment below is a bad comment because it refers to ../ghostty
   > # Builds libghostty from ../ghostty (branch flow-build: v1.3.1 + two Xcode 27)
3. if you have fixed something in the terminal, close the old debug build if running, and start a new one. Start it with an empty environment, the way the Dock does, so its terminals don't inherit your session's variables (`CLAUDECODE`, `CLAUDE_CODE_*`, `FLOW_*`, `GHOSTTY_*`); otherwise an agent run inside it thinks it is nested in yours:

   ```
   pkill -f "^<BUILT_PRODUCTS_DIR>/Flow Debug.app/Contents/MacOS/Flow Debug"
   env -i /usr/bin/open "<BUILT_PRODUCTS_DIR>/Flow Debug.app"
   ```

   Plain `open` and `osascript ... activate` both pass the caller's environment to the app. Match the whole path in `pkill`, from this checkout's `BUILT_PRODUCTS_DIR` to `Contents/MacOS/Flow Debug`: without the directory it also kills the debug builds of other checkouts, which another session may be using, a shorter pattern also kills agents started in the debug build, whose arguments carry its `flw` path, and `pkill -x Flow` kills the installed Flow too.
4. every keyboard shortcut Flow adds must be listed in the Keyboard Shortcuts window (the ? button in the title bar). The list is written by hand in `KeyboardShortcuts.all`, so add the new shortcut there whenever you add, change or remove one, named for what it does and in the section it belongs to. Open the window to check it, and add the shortcut to the site's keyboard shortcuts page at the next release. `Tests/MainMenuTests.swift` fails when a menu shortcut and the list disagree.

# code

1. a bug fix comes with a test that failed before it. if no test is possible, say why and give the steps you ran by hand.
2. before fixing something a review or audit found, reproduce it or show the path that reaches it. a finding you cannot reach is not a bug.
3. one place for each fact. a number, option key, shortcut or rule written twice will drift: give it one home and refer to it. the menu's shortcuts are checked against the shortcuts list by a test. config option keys are cases of `FlowKey` or `OptionKey`, and the lists of keys come from those enums. the chrome's sizes (gaps, margins, header and row heights, corner radii) live in `ChromeMetrics`.
4. a model tells its observers when it changes. never follow a change with a notify or refresh call from outside; if a change is not noticed, fix the model.
5. make the wrong state impossible instead of checking for it. an enum, not a set of optionals that must agree. `!` only on a constant that cannot fail.
6. nothing slow on the main thread: no files, processes or sockets in view code, property getters, `layout()` or `draw(_:)`.
7. what a type installs, it removes: event monitors, observer tokens, timers, file watchers, dispatch sources. remove them when the view leaves its window as well as in `deinit`. reach for the responder chain or a delegate before a new event monitor.
8. `deinit` never waits. no `queue.sync`, no semaphores. give the type a `stop()`.
9. a libghostty request is answered exactly once, and answered with a denial when its terminal goes away. copy what a callback lends before the callback returns.
10. leave the process's own state alone after launch: `umask`, `setenv`, `chdir`, signal handlers.
11. a workaround says what it works around and how to tell when it can go, naming the macOS or Ghostty behaviour. something odd on purpose says it is on purpose, so the next reviewer leaves it.
12. no new layer without a bug or a third copy behind it. a coordinator, registry, manager or one-implementation protocol has to remove more code than it adds.
13. layers go one way. `Workspace/` and `Agent/Shared/` use Foundation only. `Ghostty/` does not name window or sidebar types. views do no I/O.
14. a file past 600 lines, or a type doing two jobs, is split before more is added to it.
15. an exception listed in `Tests/SourceRulesTests.swift` is a debt. do not add one to make a test pass; fix the code, or ask.
16. format with `xcrun swift-format format -i -r Sources Tests Tools` before committing. never mix a reformat with a change. a commit that only reformats goes in `.git-blame-ignore-revs`; `git config blame.ignoreRevsFile .git-blame-ignore-revs` makes blame skip it.
17. run `scripts/check.sh` before saying work is done, and say what you ran by hand.

- Bad: `tab.focus(surface); store.notifyChanged()` (the caller has to remember)
- Good: `tab.focus(surface)` (the tab reports it)
- Bad: `var leaf: Leaf?; var first: PaneNode?; var second: PaneNode?`
- Good: `enum Content { case leaf(Leaf); case split(axis:first:second:) }`
- Bad: `deinit { queue.sync { cancel() } }`
- Good: `func stop()` called by the owner, and a `deinit` that only cancels
- Bad: "Added WindowChromeCoordinator to centralise chrome geometry" (a layer, no bug)
- Good: "The Help button's right edge started a sidebar resize; the handle now starts below the top row" (a bug, a fix, a test)

# releases

Before cutting a release, update the website. It lives in the `thetinygoat/getflowterm.app` repo; if you don't know where it is checked out, ask. Its own AGENTS.md says how to build and deploy it.

1. Write the changelog entry in `src/content/changelog/<version>.md`, covering every user-facing change since the last release (`git log v<last>..HEAD`). Copy the front matter of the previous entry.
2. Add or update docs in `src/content/docs/` for the features that need them (see below).
3. Write and revise both with the `/unslop` skill.
4. Start the site's dev server, give the user the links to the new changelog entry (the page and its `.md`) and any docs you changed, and work their feedback in. Deploy only once they are happy.
5. Deploy the site before `scripts/release.py <version> --publish`. Flow's update dialog loads `/changelog/<version>.md`, and publishing refuses to run until it is live.

## changelog

Follow the Changelog section of the site's AGENTS.md. The changelog is mechanical: a grouped list of what changed, never a story. Fixes and internal changes belong there, never in the docs.

## docs

A doc page is for something the user has to learn, set up or look up. Most changes don't need one.

- Needs docs: a new feature with behaviour to understand (agent status got `agents.md`), a step the user must take (trusting Codex hooks), a new setting or shortcut.
- No docs: bug fixes, polish (the sidebar scroll bar keeping its overlay style), internal changes (hooks becoming synchronous). The changelog covers them.
- Prefer extending a page to adding one: a new shortcut goes in `keyboard-shortcuts.md`, another supported agent goes in `agents.md`. A new page is for a new area of Flow, such as workspaces.

Write docs as what the user does and sees, not how Flow does it.

- Good: "Press ⇧⌘R to rename the current workspace."
- Bad: "The Workspace menu is built from the window's workspace list and binds ⇧⌘R to rename." (implementation)
- Good: "A yellow dot means the agent is waiting for you."
- Bad: "Flow maps the agent's Notification hook to a needsInput state." (only true from the inside, and changes with the code)
