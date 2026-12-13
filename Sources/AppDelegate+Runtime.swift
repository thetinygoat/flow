import AppKit
import GhosttyKit

// MARK: - GhosttyRuntimeDelegate

extension AppDelegate: GhosttyRuntimeDelegate {
    /// Ghostty's new_window binding (cmd+n) opens a workspace, which is what a
    /// window is in other terminals.
    func runtimeWantsNewWorkspace(_ runtime: GhosttyRuntime) {
        newWorkspace()
    }

    func runtime(_ runtime: GhosttyRuntime, wantsNewTabFrom surface: TerminalSurfaceView?) {
        guard let surface, let window = window(containing: surface) else { return newTab() }
        window.newTab(nextTo: surface)
    }

    func runtime(_ runtime: GhosttyRuntime, wantsSplit direction: SplitDirection, from surface: TerminalSurfaceView) -> Bool {
        guard let window = window(containing: surface) else { return false }
        window.split(surface, direction: direction)
        return true
    }

    func runtime(_ runtime: GhosttyRuntime, wantsGotoSplit direction: PaneNavigation, from surface: TerminalSurfaceView) {
        window(containing: surface)?.gotoSplit(direction, from: surface)
    }

    func runtime(_ runtime: GhosttyRuntime, wantsToggleZoomFrom surface: TerminalSurfaceView) {
        window(containing: surface)?.toggleZoom(surface)
    }

    func runtime(_ runtime: GhosttyRuntime, wantsResizeSplit direction: ResizeDirection, amount: Int, from surface: TerminalSurfaceView) {
        window(containing: surface)?.resizeSplit(surface, direction: direction, amount: amount)
    }

    func runtime(_ runtime: GhosttyRuntime, wantsEqualizeSplitsFrom surface: TerminalSurfaceView) {
        window(containing: surface)?.equalizeSplits(from: surface)
    }

    func runtime(_ runtime: GhosttyRuntime, wantsSecureKeyboardEntry enabled: Bool) {
        setSecureKeyboardEntry(enabled)
    }

    /// Ghostty's own action, which opened the list of tabs and panes Flow
    /// once had. Keys still bound to it open the nearest thing left.
    func runtime(_ runtime: GhosttyRuntime, wantsCommandPaletteFrom surface: TerminalSurfaceView) {
        window(containing: surface).map { showPalette(.workspaces, in: $0) }
    }

    func runtimeWantsReloadConfig(_ runtime: GhosttyRuntime) {
        reloadConfig()
    }

    func runtimeDidChangeColorScheme(_ runtime: GhosttyRuntime) {
        loadedSettings?.isDark = runtime.isDark
    }

    func runtimeWantsOpenConfig(_ runtime: GhosttyRuntime) {
        showSettings()
    }

    func runtime(_ runtime: GhosttyRuntime, wantsNotification title: String, body: String, from surface: TerminalSurfaceView) {
        guard let window = window(containing: surface) else { return }
        let workspace = window.store.workspace(containing: surface)?.0
        agents.route(
            notification: title, body: body, from: surface.id, workspace: workspace.map { ($0.id, $0.name) }, cwd: surface.workingDirectory ?? "")
    }

    func runtime(_ runtime: GhosttyRuntime, didFinish command: CommandFinish, in surface: TerminalSurfaceView) {
        guard let window = window(containing: surface) else { return }
        let config = runtime.config
        let when = config.notifyOnCommandFinish
        guard command.shouldAlert(when: when, inView: window.isInView(surface), minimumDuration: config.notifyOnCommandFinishAfter) else { return }
        let actions = config.notifyOnCommandFinishAction
        if actions.contains(.bell) {
            NSSound.beep()
        }
        if actions.contains(.notify) {
            let workspace = window.store.workspace(containing: surface)?.0.name ?? ""
            agents.post(title: command.title, body: command.body, subtitle: workspace, from: surface.id, evenIfInView: when == .always)
        }
    }

    func runtime(_ runtime: GhosttyRuntime, didRemoveProgressIn surface: TerminalSurfaceView) {
        agents.progressRemoved(in: surface.id)
    }

    func runtime(_ runtime: GhosttyRuntime, wantsClose surface: TerminalSurfaceView) {
        window(containing: surface)?.close(surface)
    }

    func runtime(_ runtime: GhosttyRuntime, wantsCloseTabs mode: TabCloseMode, from surface: TerminalSurfaceView) {
        window(containing: surface)?.closeTabs(mode, from: surface)
    }

    func runtime(_ runtime: GhosttyRuntime, wantsCloseWindowFrom surface: TerminalSurfaceView) {
        window(containing: surface)?.window?.performClose(nil)
    }

    func runtime(_ runtime: GhosttyRuntime, wantsGotoTab target: ghostty_action_goto_tab_e) {
        currentWindow?.gotoWorkspace(target)
    }
}
