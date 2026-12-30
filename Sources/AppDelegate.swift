import AppKit
import GhosttyKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  private var runtime: GhosttyRuntime?
  private var window: TerminalWindow?

  func applicationDidFinishLaunching(_ notification: Notification) {
    Task { await openTerminal() }
  }

  private func openTerminal() async {
    do {
      let runtime = try await GhosttyRuntime()
      self.runtime = runtime
      NSApp.mainMenu = KeyboardShortcuts.menu()
      let frame = NSRect(x: 0, y: 0, width: 960, height: 600)
      let window = TerminalWindow(
        contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
        backing: .buffered, defer: false)
      self.window = window
      window.delegate = self
      window.isReleasedWhenClosed = false
      window.contentMinSize = NSSize(width: 240, height: 120)
      let panes = PaneCanvas(runtime: runtime)
      window.install(panes)
      window.center()
      try panes.open()
      window.makeKeyAndOrderFront(nil)
      NSApp.activate()
      NotificationCenter.default.addObserver(
        self, selector: #selector(keyboardChanged),
        name: NSTextInputContext.keyboardSelectionDidChangeNotification, object: nil)
    } catch {
      let alert = NSAlert()
      alert.messageText = "Flow couldn’t start the terminal"
      alert.informativeText = "Ghostty failed during \(error)."
      alert.runModal()
      NSApp.terminate(nil)
    }
  }

  @objc private func keyboardChanged() {
    if let runtime { ghostty_app_keyboard_changed(runtime.app) }
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    if let runtime { ghostty_app_set_focus(runtime.app, true) }
  }

  func applicationDidResignActive(_ notification: Notification) {
    if let runtime { ghostty_app_set_focus(runtime.app, false) }
  }

  func windowDidBecomeKey(_ notification: Notification) {
    ((notification.object as? NSWindow)?.firstResponder as? TerminalView)?.updateFocus()
  }
  func windowDidResignKey(_ notification: Notification) {
    ((notification.object as? NSWindow)?.firstResponder as? TerminalView)?.updateFocus()
  }
  func windowDidChangeScreen(_ notification: Notification) {
    window?.panes?.tree.forEach { $0.terminal.updateDisplay() }
  }
  func windowDidChangeOcclusionState(_ notification: Notification) {
    window?.panes?.tree.forEach { $0.terminal.updateVisibility() }
  }
  func windowWillEnterFullScreen(_ notification: Notification) {
    window?.alignWindowButtons(fullScreen: true)
  }
  func windowDidExitFullScreen(_ notification: Notification) { window?.alignWindowButtons() }
  func windowDidFailToEnterFullScreen(_ window: NSWindow) { self.window?.alignWindowButtons() }

  private func confirmClose() -> Bool {
    PaneCanvas.confirmClose(window?.panes?.tree.map(\.terminal) ?? [])
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool { confirmClose() }
  func windowWillClose(_ notification: Notification) { stop() }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    confirmClose() ? .terminateNow : .terminateCancel
  }

  func applicationWillTerminate(_ notification: Notification) { stop() }

  private func stop() {
    NotificationCenter.default.removeObserver(self)
    window?.panes?.stop()
    window = nil
    runtime = nil
  }
}
