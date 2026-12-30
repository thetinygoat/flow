import AppKit
import Carbon
import GhosttyKit
import XCTest

/// Two live terminals side by side in one window, each with its own shell.
/// Checks that Ghostty's focus and secure input follow the first responder
/// when it moves between them, by `makeFirstResponder` and by a click.
///
/// Each shell turns on focus reporting and sends every three bytes it receives
/// back as an OSC 7501 record, so a pane's reports are read from that pane and
/// never from the window they share.
@MainActor
final class PaneFocusTests: XCTestCase {
  // The test runner is a background process. This gives the window key status
  // without taking the user's key window.
  private final class TestWindow: NSWindow {
    var key = false
    override var isKeyWindow: Bool { key }
  }

  private struct Panes {
    let window: TestWindow
    let left: TerminalView
    let right: TerminalView

    /// What AppKit does when the window gains or loses key status.
    @MainActor
    func windowBecameKey(_ key: Bool) {
      window.key = key
      updateFocus()
    }

    @MainActor
    func updateFocus() {
      left.updateFocus()
      right.updateFocus()
    }

    @MainActor
    func click(_ view: TerminalView) throws {
      let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try XCTUnwrap(
          NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
      }
    }
  }

  private static let focusIn = "1b5b49"
  private static let focusOut = "1b5b4f"

  /// The bytes a pane's shell has received, three at a time, in hex.
  private func received(_ view: TerminalView) -> [String] {
    view.statuses.records.map(\.app).filter { $0 != "ready" }
  }

  private func withPanes(
    left: String, right: String, check: (Panes) async throws -> Void
  ) async throws {
    _ = NSApplication.shared
    let runtime = try await GhosttyRuntime()
    let frame = NSRect(x: 0, y: 0, width: 800, height: 320)
    let window = TestWindow(
      contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let content = try XCTUnwrap(window.contentView)
    let panes = Panes(
      window: window,
      left: TerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 320)),
      right: TerminalView(frame: NSRect(x: 400, y: 0, width: 400, height: 320)))
    content.addSubview(panes.left)
    content.addSubview(panes.right)
    defer {
      panes.left.stop()
      panes.right.stop()
      window.close()
    }
    for (view, script) in [(panes.left, left), (panes.right, right)] {
      let quoted = script.replacingOccurrences(of: "'", with: "'\\''")
      try view.start(runtime, command: "/bin/sh -c '\(quoted)'")
    }
    try await waitFor("both shells") {
      panes.left.statuses.records.first?.app == "ready"
        && panes.right.statuses.records.first?.app == "ready"
    }
    try await check(panes)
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

  /// Long enough for a report to cross the PTY and come back.
  private func settle() async throws { try await Task.sleep(for: .milliseconds(300)) }

  private let reporter = #"""
    stty raw -echo
    printf '\033[?1004h\033]7501;state=idle:id=0:app=ready\007'
    n=0
    while :; do
      bytes=$(dd bs=1 count=3 2>/dev/null | od -An -tx1 | tr -d ' \n')
      [ -n "$bytes" ] || exit 0
      n=$((n + 1))
      printf '\033]7501;state=idle:id=%d:app=%s\007' "$n" "$bytes"
    done
    """#

  func testFocusReportsFollowTheFirstResponder() async throws {
    let (focusIn, focusOut) = (Self.focusIn, Self.focusOut)
    try await withPanes(left: reporter, right: reporter) { panes in
      // Ghostty reports the current state as soon as a program turns reporting
      // on. Neither pane has focus yet.
      var left = [focusOut]
      var right = [focusOut]
      try await waitFor("the initial reports") {
        received(panes.left) == left && received(panes.right) == right
      }

      // The window becomes key with the left pane as first responder.
      XCTAssertTrue(panes.window.makeFirstResponder(panes.left))
      panes.windowBecameKey(true)
      left.append(focusIn)
      try await waitFor("left focus in") { received(panes.left) == left }
      XCTAssertEqual(received(panes.right), right)

      // The first responder moves to the right pane. Nothing but AppKit's own
      // resign and become calls tells the panes.
      XCTAssertTrue(panes.window.makeFirstResponder(panes.right))
      left.append(focusOut)
      right.append(focusIn)
      try await settle()
      XCTExpectFailure("Focus is only re-derived when the window's key status changes") {
        XCTAssertEqual(received(panes.left), left)
        XCTAssertEqual(received(panes.right), right)
      }
      // Once each pane is asked, Ghostty reports to each shell separately.
      panes.updateFocus()
      try await waitFor("reports after an explicit update") {
        received(panes.left) == left && received(panes.right) == right
      }

      // A click in the left pane makes it first responder again.
      try panes.click(panes.left)
      XCTAssertTrue(panes.window.firstResponder === panes.left)
      left.append(focusIn)
      right.append(focusOut)
      try await settle()
      XCTExpectFailure("A click moves the first responder but not Ghostty's focus") {
        XCTAssertEqual(received(panes.left), left)
        XCTAssertEqual(received(panes.right), right)
      }
      panes.updateFocus()
      try await waitFor("reports after the click and an explicit update") {
        received(panes.left) == left && received(panes.right) == right
      }

      // The window loses key status. Only the focused pane hears about it.
      panes.windowBecameKey(false)
      left.append(focusOut)
      try await waitFor("left focus out") { received(panes.left) == left }
      XCTAssertEqual(received(panes.right), right)
    }
  }

  func testSecureInputIsReleasedWhenFocusMovesToAnotherPane() async throws {
    // The system flag covers every app, so another owner would hide our changes.
    try XCTSkipIf(IsSecureEventInputEnabled(), "Another application has secure input enabled")
    // The left shell waits at a prompt that doesn't echo, as a password prompt does.
    let prompt = #"""
      stty icanon -echo
      printf '\033]7501;state=idle:id=0:app=ready\007'
      read -r line
      """#
    let plain = #"""
      stty icanon echo
      printf '\033]7501;state=idle:id=0:app=ready\007'
      read -r line
      """#
    try await withPanes(left: prompt, right: plain) { panes in
      XCTAssertTrue(panes.window.makeFirstResponder(panes.left))
      panes.windowBecameKey(true)
      try await waitFor("secure input at the prompt") { IsSecureEventInputEnabled() }

      // Focus moves to the pane with no password prompt.
      XCTAssertTrue(panes.window.makeFirstResponder(panes.right))
      try await settle()
      XCTExpectFailure("Secure input stays on while keys go to the other pane") {
        XCTAssertFalse(IsSecureEventInputEnabled())
      }
      panes.updateFocus()
      XCTAssertFalse(IsSecureEventInputEnabled())

      // Clicking back into the prompt turns it on again.
      try panes.click(panes.left)
      XCTAssertTrue(panes.window.firstResponder === panes.left)
      try await settle()
      XCTExpectFailure("A click moves the first responder but not Ghostty's focus") {
        XCTAssertTrue(IsSecureEventInputEnabled())
      }
      panes.updateFocus()
      try await waitFor("secure input back at the prompt") { IsSecureEventInputEnabled() }

      panes.windowBecameKey(false)
      XCTAssertFalse(IsSecureEventInputEnabled())
    }
    XCTAssertFalse(IsSecureEventInputEnabled())
  }
}
