import AppKit
import GhosttyKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  private var runtime: GhosttyRuntime?
  private var window: NSWindow?
  private var terminal: TerminalView?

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
      let terminal = TerminalView(frame: frame)
      self.terminal = terminal
      // Ghostty owns the Metal layer. Previews must be siblings of its view.
      terminal.autoresizingMask = [.width, .height]
      window.contentView?.addSubview(terminal)
      window.center()
      try terminal.start(runtime)
      window.makeFirstResponder(terminal)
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
  func windowDidChangeScreen(_ notification: Notification) { terminal?.updateDisplay() }
  func windowDidChangeOcclusionState(_ notification: Notification) { terminal?.updateVisibility() }

  private func confirmClose() -> Bool {
    guard let surface = terminal?.surface, ghostty_surface_needs_confirm_quit(surface) else {
      return true
    }
    let alert = NSAlert()
    alert.messageText = "Close this terminal?"
    alert.informativeText = "Closing the terminal will stop its running processes."
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Close Terminal")
    return alert.runModal() == .alertSecondButtonReturn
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
    terminal?.stop()
    terminal = nil
    runtime = nil
  }
}
