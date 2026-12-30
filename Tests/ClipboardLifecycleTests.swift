import AppKit
import GhosttyKit
import XCTest

/// What happens to clipboard confirmations when more than one is waiting, and
/// when the shell goes away behind one. Every request here is a paste of text
/// given to Ghostty directly, so no pasteboard is read or written.
@MainActor
final class ClipboardLifecycleTests: XCTestCase {
  private final class Delegate: NSObject, NSWindowDelegate {
    var asked = 0
    var closed = 0
    func windowShouldClose(_ sender: NSWindow) -> Bool {
      asked += 1
      return true
    }
    func windowWillClose(_ notification: Notification) { closed += 1 }
  }

  private func withShell(
    _ script: String,
    check: (NSWindow, TerminalView, ghostty_surface_t, Delegate) async throws -> Void
  ) async throws {
    _ = NSApplication.shared
    let runtime = try GhosttyRuntime()
    let frame = NSRect(x: 0, y: 0, width: 600, height: 320)
    // Closable, as the app's window is. AppKit refuses performClose without a close button.
    let window = NSWindow(
      contentRect: frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    let delegate = Delegate()
    let view = TerminalView(frame: frame)
    window.isReleasedWhenClosed = false
    // AppKit shows a window to attach a sheet to it. Keep both off the screen.
    window.alphaValue = 0
    window.delegate = delegate
    window.contentView = view
    defer {
      view.stop()
      if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) }
      window.close()
    }
    let quoted = script.replacingOccurrences(of: "'", with: "'\\''")
    try view.start(runtime, command: "/bin/sh -c '\(quoted)'")
    try await check(window, view, XCTUnwrap(view.surface), delegate)
  }

  private func waitFor(
    _ description: String, file: StaticString = #filePath, line: UInt = #line,
    _ predicate: () -> Bool
  ) async throws {
    for _ in 0..<150 {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(predicate(), "Timed out waiting for \(description)", file: file, line: line)
  }

  /// Long enough for anything queued on the main queue to have run.
  private func settle() async throws { try await Task.sleep(for: .milliseconds(200)) }

  private func paste(_ text: String, into surface: ghostty_surface_t, in window: NSWindow) {
    text.withCString { ghostty_surface_paste_text(surface, $0, UInt(text.utf8.count)) }
    window.attachedSheet?.alphaValue = 0
  }

  // The child only reads bytes. A title change acknowledges exactly what reached the PTY.
  private let reader = #"""
    stty raw -echo
    receive() {
      bytes=$(dd bs=1 count="$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')
      printf '\033]2;%s\007' "$bytes"
    }
    printf '\033[?2004l\033]2;ready\007'
    """#

  /// A second request arrives while the first one's sheet is up.
  func testSecondRequestBehindASheetIsAnsweredOnceAndTheFirstSurvives() async throws {
    try await withShell(reader + "\nreceive 3\nreceive 1\nreceive 1") { window, view, surface, _ in
      try await waitFor("unbracketed mode") { window.title == "ready" }
      paste("a\nb", into: surface, in: window)
      let sheet = try XCTUnwrap(window.attachedSheet)
      XCTAssertEqual(view.pendingClipboardRequests.count, 1)
      let first = try XCTUnwrap(view.pendingClipboardRequests.first)

      // Ghostty gives each request its own state, so both are pending at once.
      paste("c\nd", into: surface, in: window)
      XCTAssertEqual(view.pendingClipboardRequests.count, 2)
      try await waitFor("second request answered") { view.pendingClipboardRequests.count == 1 }
      XCTAssertEqual(view.pendingClipboardRequests, [first])
      XCTAssertTrue(window.attachedSheet === sheet)

      // Approving the first delivers only its text. The x that follows shows
      // that nothing from the second request reached the shell.
      window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
      try await waitFor("a, carriage return, b") { window.title == "610d62" }
      XCTAssertTrue(view.pendingClipboardRequests.isEmpty)
      view.sendCommitted("x")
      try await waitFor("only x after the approved paste") { window.title == "78" }

      // The denied request is gone for good. A later one gets its own sheet.
      XCTAssertNil(window.attachedSheet)
      paste("e\nf", into: surface, in: window)
      let later = try XCTUnwrap(window.attachedSheet)
      XCTAssertEqual(view.pendingClipboardRequests.count, 1)
      window.endSheet(later, returnCode: .alertFirstButtonReturn)
      try await waitFor("cancel") { view.pendingClipboardRequests.isEmpty }
      view.sendCommitted("y")
      try await waitFor("only y after the cancelled paste") { window.title == "79" }
    }
  }

  /// Stopping with two requests pending answers each of them once. A second
  /// answer would free the request's state twice.
  func testStopAnswersEveryPendingRequestOnce() async throws {
    try await withShell(reader + "\nreceive 1") { window, view, surface, _ in
      try await waitFor("unbracketed mode") { window.title == "ready" }
      paste("a\nb", into: surface, in: window)
      let sheet = try XCTUnwrap(window.attachedSheet)
      paste("c\nd", into: surface, in: window)
      XCTAssertEqual(view.pendingClipboardRequests.count, 2)

      // The second request's denial is still queued, and the sheet is still up.
      view.stop()
      XCTAssertTrue(view.pendingClipboardRequests.isEmpty)
      XCTAssertNil(view.surface)
      try await settle()
      window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
      try await waitFor("sheet dismissal") { window.attachedSheet == nil }
      XCTAssertTrue(view.pendingClipboardRequests.isEmpty)
    }
  }

  // Ghostty keeps a terminal started with an explicit command open after the
  // command ends, and closes it on the next key. The app's own shell closes
  // without the key. Either way Ghostty then asks the host to close once.
  private func endShellAndAskToClose(_ view: TerminalView, _ surface: ghostty_surface_t)
    async throws
  {
    ghostty_surface_text(surface, "\r", 1)
    try await waitFor("shell exit") { ghostty_surface_process_exited(surface) }
    view.sendCommitted("x")
    try await settle()
  }

  /// The control for the test below: with no sheet, the window closes.
  func testShellExitClosesTheWindow() async throws {
    try await withShell("read -r line") { _, view, surface, delegate in
      try await endShellAndAskToClose(view, surface)
      XCTAssertEqual(delegate.asked, 1)
      XCTAssertEqual(delegate.closed, 1)
    }
  }

  /// The shell exits while a confirmation sheet is up. AppKit disables the
  /// close button under a sheet and refuses performClose, and nothing asks again.
  func testShellExitBehindASheetStillClosesTheWindow() async throws {
    try await withShell("read -r line") { window, view, surface, delegate in
      paste("a\nb", into: surface, in: window)
      XCTAssertNotNil(window.attachedSheet)
      try await endShellAndAskToClose(view, surface)
      if let sheet = window.attachedSheet {
        window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
      }
      try await settle()

      // Whatever happens to the window, the paste is answered and never sent.
      XCTAssertTrue(view.pendingClipboardRequests.isEmpty)
      XCTAssertNil(window.attachedSheet)
      XCTExpectFailure("The window stays open until another key is pressed")
      XCTAssertEqual(delegate.closed, 1)
    }
  }
}
