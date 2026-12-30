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
  private struct Panes {
    let window: TerminalTestWindow
    let left: TerminalView
    let right: TerminalView

    /// What AppKit does when the window gains or loses key status.
    @MainActor
    func windowBecameKey(_ key: Bool) {
      window.focused = key
      let name = key ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification
      NotificationCenter.default.post(name: name, object: window)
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
    let window = TerminalTestWindow(
      contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let delegate = AppDelegate()
    window.delegate = delegate
    defer { withExtendedLifetime(delegate) { window.delegate = nil } }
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

  private let metadata = #"""
    stty -echo
    printf '\033]7501;state=idle:id=job:app=ready\007'
    while read -r name; do
      case "$name" in
        clear) printf '\033]7501;state=clear\007' ;;
        reset) printf '\033]9;4;0\007\033]7501;state=clear\007' ;;
        message)
          printf '\033]9;Review requested\007\033]9;4;4;75\007'
          ;;
        notify)
          printf '\033]777;notify;Tests;Finished\007\033]777;notify;Tests;Finished\007'
          printf '\033]9;4;1;42\007'
          ;;
        *)
          printf '\033]2;%s shell\007\033]7501;state=working:id=job:app=%s\007' "$name" "$name"
          ;;
      esac
    done
    """#

  func testWindowShowsOnlyTheSelectedTerminalsTitleAndStatus() async throws {
    try await withPanes(left: metadata, right: metadata) { panes in
      let window = panes.window
      XCTAssertTrue(window.makeFirstResponder(panes.left))
      panes.windowBecameKey(true)
      panes.left.sendCommitted("left\r")
      try await waitFor("left status") { panes.left.statuses.records.first?.app == "left" }
      panes.right.sendCommitted("right\r")
      try await waitFor("right status") { panes.right.statuses.records.first?.app == "right" }
      XCTAssertEqual(window.title, "left shell")
      XCTAssertEqual(window.subtitle, "left · Working")

      try panes.click(panes.right)
      XCTAssertEqual(window.title, "right shell")
      XCTAssertEqual(window.subtitle, "right · Working")
      panes.windowBecameKey(false)
      panes.left.sendCommitted("clear\r")
      try await waitFor("background clear") { panes.left.statuses.records.isEmpty }
      XCTAssertEqual(window.title, "right shell")
      XCTAssertEqual(window.subtitle, "right · Working")
      panes.windowBecameKey(true)
      XCTAssertTrue(window.makeFirstResponder(panes.left))
      XCTAssertEqual(window.title, "left shell")
      XCTAssertEqual(window.subtitle, "")
      panes.right.stop()
      XCTAssertEqual(window.title, "left shell")
      XCTAssertEqual(window.subtitle, "")
    }
  }

  func testBackgroundTitleCannotTakeSelectionWhenFocusLeavesTheTerminal() async throws {
    try await withPanes(left: metadata, right: metadata) { panes in
      let window = panes.window
      panes.windowBecameKey(true)
      XCTAssertTrue(window.makeFirstResponder(panes.right))
      panes.right.sendCommitted("right\r")
      try await waitFor("right title") { window.title == "right shell" }
      XCTAssertTrue(window.makeFirstResponder(nil))
      panes.left.sendCommitted("background\r")
      try await waitFor("background status") {
        panes.left.statuses.records.first?.app == "background"
      }
      XCTAssertEqual(window.title, "right shell")
      XCTAssertEqual(window.subtitle, "right · Working")
      panes.right.isHidden = true
      XCTAssertEqual(window.title, "background shell")
      XCTAssertEqual(window.subtitle, "background · Working")
      panes.right.isHidden = false
      XCTAssertEqual(window.title, "background shell")
      XCTAssertTrue(window.makeFirstResponder(panes.right))
      XCTAssertEqual(window.title, "right shell")
      XCTAssertEqual(window.subtitle, "right · Working")
    }
  }

  func testIdenticalNotificationsAreRateLimitedIndependently() async throws {
    try await withPanes(left: metadata, right: metadata) { panes in
      var received: [ObjectIdentifier: [TerminalEvent]] = [:]
      for pane in [panes.left, panes.right] {
        pane.onEvent = { source, event in
          received[ObjectIdentifier(source), default: []].append(event)
        }
      }
      let left = ObjectIdentifier(panes.left)
      let right = ObjectIdentifier(panes.right)
      XCTAssertTrue(panes.window.makeFirstResponder(panes.left))
      panes.windowBecameKey(true)
      panes.left.sendCommitted("notify\r")
      panes.right.sendCommitted("notify\r")
      let progress = TerminalEvent.progress(.init(state: .set, percent: 42))
      try await waitFor("both notification batches") {
        received[left]?.last == progress && received[right]?.last == progress
      }
      let notice = TerminalEvent.Notification(title: "Tests", body: "Finished")
      let expected: [TerminalEvent] = [.notification(notice), progress]
      XCTAssertEqual(received[left], expected)
      XCTAssertEqual(received[right], expected)
      XCTAssertNil(panes.left.unreadNotification)
      XCTAssertEqual(panes.right.unreadNotification, notice)
      XCTAssertEqual(panes.window.subtitle, "ready · Idle")

      panes.left.sendCommitted("reset\r")
      try await waitFor("clearing just the left pane") { panes.left.statuses.records.isEmpty }
      XCTAssertNil(panes.left.progress)
      XCTAssertEqual(panes.right.progress, .init(state: .set, percent: 42))
      XCTAssertEqual(panes.right.unreadNotification, notice)
      try panes.click(panes.right)
      XCTAssertNil(panes.right.unreadNotification)
      XCTAssertEqual(panes.window.subtitle, "ready · Idle")
    }
  }

  func testReturningToTheWindowReadsOnlyTheSelectedTerminalsNotification() async throws {
    try await withPanes(left: metadata, right: metadata) { panes in
      XCTAssertTrue(panes.window.makeFirstResponder(panes.left))
      panes.windowBecameKey(true)
      panes.windowBecameKey(false)
      panes.left.sendCommitted("message\r")
      panes.right.sendCommitted("notify\r")
      try await waitFor("different progress on each surface") {
        panes.left.progress?.percent == 75 && panes.right.progress?.percent == 42
      }
      XCTAssertEqual(panes.left.unreadNotification, .init(title: "", body: "Review requested"))
      let other = TerminalEvent.Notification(title: "Tests", body: "Finished")
      XCTAssertEqual(panes.right.unreadNotification, other)
      panes.windowBecameKey(true)
      XCTAssertNil(panes.left.unreadNotification)
      XCTAssertEqual(panes.right.unreadNotification, other)
      XCTAssertEqual(panes.left.progress, .init(state: .paused, percent: 75))
      XCTAssertEqual(panes.right.progress, .init(state: .set, percent: 42))
      XCTAssertEqual(panes.window.subtitle, "ready · Idle")
    }
  }

  func testMovingTheSelectedTerminalLeavesEachWindowWithItsOwnState() async throws {
    try await withPanes(left: metadata, right: metadata) { panes in
      panes.left.sendCommitted("left\r")
      panes.right.sendCommitted("right\r")
      try await waitFor("separate statuses") {
        panes.left.statuses.records.first?.app == "left"
          && panes.right.statuses.records.first?.app == "right"
      }
      XCTAssertTrue(panes.window.makeFirstResponder(panes.right))
      XCTAssertEqual(panes.window.title, "right shell")
      panes.right.removeFromSuperview()
      XCTAssertEqual(panes.window.title, "left shell")
      XCTAssertEqual(panes.window.subtitle, "left · Working")

      panes.right.sendCommitted("notify\r")
      try await waitFor("detached notification") { panes.right.unreadNotification != nil }
      XCTAssertNil(panes.left.unreadNotification)
      XCTAssertNil(panes.left.progress)
      let destination = TerminalTestWindow(
        contentRect: panes.right.frame, styleMask: [.titled], backing: .buffered, defer: false)
      destination.isReleasedWhenClosed = false
      defer { destination.close() }
      destination.contentView?.addSubview(panes.right)
      XCTAssertEqual(destination.title, "right shell")
      XCTAssertEqual(destination.subtitle, "right · Working")
      XCTAssertEqual(panes.right.unreadNotification?.body, "Finished")
      panes.left.sendCommitted("again\r")
      try await waitFor("original window update") { panes.window.title == "again shell" }
      XCTAssertEqual(destination.title, "right shell")
      XCTAssertEqual(destination.subtitle, "right · Working")
      panes.right.stop()
      XCTAssertNil(panes.right.unreadNotification)
      XCTAssertNil(panes.right.progress)
      XCTAssertTrue(panes.right.statuses.records.isEmpty)
      XCTAssertEqual(destination.title, "Flow")
      XCTAssertEqual(destination.subtitle, "")
      XCTAssertEqual(panes.window.subtitle, "again · Working")
    }
  }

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
      try await waitFor("reports after switching responders") {
        received(panes.left) == left && received(panes.right) == right
      }

      // A click in the left pane makes it first responder again.
      try panes.click(panes.left)
      XCTAssertTrue(panes.window.firstResponder === panes.left)
      left.append(focusIn)
      right.append(focusOut)
      try await waitFor("reports after the click") {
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
      XCTAssertFalse(IsSecureEventInputEnabled())

      // Clicking back into the prompt turns it on again.
      try panes.click(panes.left)
      XCTAssertTrue(panes.window.firstResponder === panes.left)
      try await waitFor("secure input back at the prompt") { IsSecureEventInputEnabled() }

      panes.windowBecameKey(false)
      XCTAssertFalse(IsSecureEventInputEnabled())
    }
    XCTAssertFalse(IsSecureEventInputEnabled())
  }
}
