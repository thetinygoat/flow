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

  func testWorkingDirectoryCopiesItsPath() {
    var value = action(GHOSTTY_ACTION_PWD)
    let event = "/tmp/a b/한글".withCString { path in
      value.action.pwd = .init(pwd: path)
      return TerminalEvent(value)
    }
    XCTAssertEqual(event, .workingDirectory("/tmp/a b/한글"))
    "".withCString { value.action.pwd = .init(pwd: $0) }
    XCTAssertEqual(TerminalEvent(value), .workingDirectory(""))
    value.action.pwd = .init(pwd: nil)
    XCTAssertEqual(TerminalEvent(value), .workingDirectory(""))
  }

  func testColorKeepsItsTargetAndComponents() {
    var value = action(GHOSTTY_ACTION_COLOR_CHANGE)
    func color(_ kind: Int32) -> TerminalEvent? {
      value.action.color_change = .init(
        kind: ghostty_action_color_kind_e(rawValue: kind), r: 16, g: 32, b: 255)
      return TerminalEvent(value)
    }
    let rgb = TerminalEvent.RGB(red: 16, green: 32, blue: 255)
    XCTAssertEqual(color(GHOSTTY_ACTION_COLOR_KIND_FOREGROUND.rawValue), .color(.foreground, rgb))
    XCTAssertEqual(color(GHOSTTY_ACTION_COLOR_KIND_BACKGROUND.rawValue), .color(.background, rgb))
    XCTAssertEqual(color(GHOSTTY_ACTION_COLOR_KIND_CURSOR.rawValue), .color(.cursor, rgb))
    XCTAssertEqual(color(0), .color(.palette(0), rgb))
    XCTAssertEqual(color(255), .color(.palette(255), rgb))
    XCTAssertNil(color(256))
    XCTAssertNil(color(-4))
  }

  func testRendererHealth() {
    var value = action(GHOSTTY_ACTION_RENDERER_HEALTH)
    value.action.renderer_health = GHOSTTY_RENDERER_HEALTH_HEALTHY
    XCTAssertEqual(TerminalEvent(value), .rendererHealthy(true))
    value.action.renderer_health = GHOSTTY_RENDERER_HEALTH_UNHEALTHY
    XCTAssertEqual(TerminalEvent(value), .rendererHealthy(false))
    value.action.renderer_health = ghostty_action_renderer_health_e(99)
    XCTAssertNil(TerminalEvent(value))
  }

  func testOtherActionsAreNotEvents() {
    XCTAssertNil(TerminalEvent(action(GHOSTTY_ACTION_RING_BELL)))
    XCTAssertNil(TerminalEvent(action(GHOSTTY_ACTION_SET_TITLE)))
    XCTAssertNil(TerminalEvent(action(GHOSTTY_ACTION_PROGRAM_STATUS)))
  }

  /// Runs a shell script in a real embedded terminal and collects what it reports.
  @MainActor
  private func events(
    from script: String, routing tag: ghostty_action_tag_e? = nil,
    until done: ([TerminalEvent]) -> Bool,
    then check: (TerminalView, NSWindow) -> Void = { _, _ in }
  ) async throws -> [TerminalEvent] {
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
    if let tag, !view.handle(action(tag)) {
      throw XCTSkip("TerminalView doesn't pass this action to onEvent")
    }
    var events: [TerminalEvent] = []
    view.onEvent = { events.append($0) }
    // The shell stays alive at the end so the terminal is still open when the
    // events are read.
    let quoted = (script + "\nsleep 30").replacingOccurrences(of: "'", with: "'\\''")
    try view.start(runtime, command: "/bin/sh -c '\(quoted)'")
    for _ in 0..<240 where !done(events) {
      try await Task.sleep(for: .milliseconds(25))
    }
    check(view, window)
    return events
  }

  @MainActor
  func testEventsFromShellThroughEmbeddedSurface() async throws {
    // Ghostty allows one notification a second.
    let script = #"""
      printf '\033]9;Build finished\007'
      printf '\033]9;4;1;40\007\033]9;4;3\007\033]9;4;2;90\033\\\033]9;4;0\007'
      sleep 1.2
      printf '\033]777;notify;Tests;3 failed\033\\'
      printf '\033]133;C\007'
      sleep 0.3
      printf '\033]133;D;7\007'
      """#
    let events = try await events(from: script) {
      if case .commandFinished = $0.last { return true }
      return false
    } then: { view, window in
      // None of these are program status, and none change what the window shows.
      XCTAssertTrue(view.statuses.records.isEmpty)
      XCTAssertEqual(window.subtitle, "")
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
  }

  @MainActor
  func testDirectoryAndColorsFromShellThroughEmbeddedSurface() async throws {
    let script = #"""
      printf '\033]7;file://localhost/private/tmp/a%%20b\007'
      printf '\033]7;file://elsewhere.invalid/private/tmp\007'
      printf '\033]11;#102030\007\033]10;rgb:aa/bb/cc\007\033]12;#ff0000\033\\'
      printf '\033]4;5;#010203\007\033]104;5\007\033]111\007'
      printf '\033]7;\007'
      """#
    let events = try await events(from: script, routing: GHOSTTY_ACTION_PWD) {
      $0.count > 1 && $0.last == .workingDirectory("")
    }
    // The second report names another machine, so Ghostty drops it.
    guard events.count == 8, case .color(.palette(5), let palette) = events[5],
      case .color(.background, let background) = events[6]
    else { return XCTFail("\(events)") }
    XCTAssertEqual(
      Array(events.prefix(5)),
      [
        .workingDirectory("/private/tmp/a b"),
        .color(.background, .init(red: 0x10, green: 0x20, blue: 0x30)),
        .color(.foreground, .init(red: 0xAA, green: 0xBB, blue: 0xCC)),
        .color(.cursor, .init(red: 0xFF, green: 0, blue: 0)),
        .color(.palette(5), .init(red: 1, green: 2, blue: 3)),
      ])
    // A reset reports the default it restored, which belongs to Ghostty's config.
    XCTAssertNotEqual(palette, .init(red: 1, green: 2, blue: 3))
    XCTAssertNotEqual(background, .init(red: 0x10, green: 0x20, blue: 0x30))
    XCTAssertEqual(events[7], .workingDirectory(""))
  }
}
