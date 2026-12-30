import AppKit
import GhosttyKit
import XCTest

final class TerminalEventTests: XCTestCase {
  private func action(_ tag: ghostty_action_tag_e) -> ghostty_action_s {
    var action = ghostty_action_s()
    action.tag = tag
    return action
  }

  func testNotificationCopiesItsText() {
    var value = action(GHOSTTY_ACTION_DESKTOP_NOTIFICATION)
    let event = "Build".withCString { title in
      "3 tests failed ✗".withCString { body in
        value.action.desktop_notification = .init(title: title, body: body)
        return TerminalEvent(value)
      }
    }
    XCTAssertEqual(event, .notification(title: "Build", body: "3 tests failed ✗"))

    value.action.desktop_notification = .init(title: nil, body: nil)
    XCTAssertEqual(TerminalEvent(value), .notification(title: "", body: ""))
  }

  func testProgressKeepsStateAndOptionalPercent() {
    var value = action(GHOSTTY_ACTION_PROGRESS_REPORT)
    func progress(
      _ state: ghostty_action_progress_report_state_e, _ percent: Int8
    ) -> TerminalEvent? {
      value.action.progress_report = .init(state: state, progress: percent)
      return TerminalEvent(value)
    }
    XCTAssertEqual(
      progress(GHOSTTY_PROGRESS_STATE_SET, 40), .progress(.init(state: .set, percent: 40)))
    XCTAssertEqual(
      progress(GHOSTTY_PROGRESS_STATE_SET, 0), .progress(.init(state: .set, percent: 0)))
    XCTAssertEqual(
      progress(GHOSTTY_PROGRESS_STATE_ERROR, 100), .progress(.init(state: .error, percent: 100)))
    XCTAssertEqual(
      progress(GHOSTTY_PROGRESS_STATE_INDETERMINATE, -1),
      .progress(.init(state: .indeterminate, percent: nil)))
    XCTAssertEqual(
      progress(GHOSTTY_PROGRESS_STATE_PAUSE, -1), .progress(.init(state: .paused, percent: nil)))
    XCTAssertEqual(
      progress(GHOSTTY_PROGRESS_STATE_REMOVE, -1), .progress(.init(state: .remove, percent: nil)))
    XCTAssertNil(progress(ghostty_action_progress_report_state_e(99), 10))
  }

  func testCommandFinishedKeepsExitCodeAndDuration() {
    var value = action(GHOSTTY_ACTION_COMMAND_FINISHED)
    value.action.command_finished = .init(exit_code: 130, duration: 1_500_000_000)
    XCTAssertEqual(
      TerminalEvent(value), .commandFinished(exitCode: 130, duration: .milliseconds(1500)))
    value.action.command_finished = .init(exit_code: 0, duration: 0)
    XCTAssertEqual(TerminalEvent(value), .commandFinished(exitCode: 0, duration: .zero))
    value.action.command_finished = .init(exit_code: -1, duration: 7)
    XCTAssertEqual(TerminalEvent(value), .commandFinished(exitCode: nil, duration: .nanoseconds(7)))
  }

  func testOtherActionsAreNotEvents() {
    XCTAssertNil(TerminalEvent(action(GHOSTTY_ACTION_RING_BELL)))
    XCTAssertNil(TerminalEvent(action(GHOSTTY_ACTION_SET_TITLE)))
    XCTAssertNil(TerminalEvent(action(GHOSTTY_ACTION_PROGRAM_STATUS)))
  }

  /// Runs the sequences through a real PTY and Ghostty's parser.
  @MainActor
  func testEventsFromShellThroughEmbeddedSurface() async throws {
    _ = NSApplication.shared
    let runtime = try GhosttyRuntime()
    let frame = NSRect(x: 0, y: 0, width: 640, height: 400)
    let window = NSWindow(
      contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    let view = TerminalView(frame: frame)
    window.isReleasedWhenClosed = false
    window.contentView = view
    defer {
      view.stop()
      window.close()
    }
    var events: [TerminalEvent] = []
    view.onEvent = { events.append($0) }

    // Ghostty allows one notification a second. The shell stays alive at the
    // end so the terminal is still open when the events are read.
    let command = #"""
      printf '\033]9;Build finished\007'
      printf '\033]9;4;1;40\007\033]9;4;3\007\033]9;4;2;90\033\\\033]9;4;0\007'
      sleep 1.2
      printf '\033]777;notify;Tests;3 failed\033\\'
      printf '\033]133;C\007'
      sleep 0.3
      printf '\033]133;D;7\007'
      sleep 30
      """#
    let quoted = command.replacingOccurrences(of: "'", with: "'\\''")
    try view.start(runtime, command: "/bin/sh -c '\(quoted)'")
    for _ in 0..<240 {
      if case .commandFinished = events.last { break }
      try await Task.sleep(for: .milliseconds(25))
    }

    guard events.count == 7, case .commandFinished(let exitCode, let duration) = events[6] else {
      return XCTFail("\(events)")
    }
    XCTAssertEqual(
      Array(events.prefix(6)),
      [
        .notification(title: "", body: "Build finished"),
        .progress(.init(state: .set, percent: 40)),
        .progress(.init(state: .indeterminate, percent: nil)),
        .progress(.init(state: .error, percent: 90)),
        .progress(.init(state: .remove, percent: nil)),
        .notification(title: "Tests", body: "3 failed"),
      ])
    XCTAssertEqual(exitCode, 7)
    XCTAssertGreaterThanOrEqual(duration, .milliseconds(250))
    XCTAssertLessThan(duration, .seconds(5))
    // None of these are program status, and none change what the window shows.
    XCTAssertTrue(view.statuses.records.isEmpty)
    XCTAssertEqual(window.subtitle, "")
  }
}
