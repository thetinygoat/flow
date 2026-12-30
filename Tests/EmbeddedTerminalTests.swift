import AppKit
import GhosttyKit
import XCTest

final class EmbeddedTerminalTests: XCTestCase {
  @MainActor
  func testOSC7501FromShellThroughEmbeddedSurface() async throws {
    _ = NSApplication.shared
    let runtime = try await GhosttyRuntime()
    let frame = NSRect(x: 0, y: 0, width: 640, height: 400)
    let window = TerminalWindow(
      contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    let view = TerminalView(frame: frame)
    window.isReleasedWhenClosed = false
    window.contentView = view
    defer {
      view.stop()
      window.close()
    }

    // Read the actual PTY replies, including their terminators, before reporting success.
    let message = String(repeating: "✓", count: 128)
    let command = #"""
      stty raw -echo min 0 time 15
      verify() {
          expected=$(printf '\033]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth%b' "$1")
          printf '\033]7501;?%b' "$1"
          actual=$(dd bs=1 count="${#expected}" 2>/dev/null)
          test "$actual" = "$expected"
      }
      if verify '\007' && verify '\033\\'; then
          printf '\033]7501;state=idle:id=stale\007\033c'
          printf '\033]2;%s %s\007' "$TERM_PROGRAM" "$TERM_PROGRAM_VERSION"
          printf '\033]7501;state=idle:id=old/child\007\033]7501;state=clear:id=old\007'
          printf '\033]7501;state=working:id=build:app=make:msg=\#(Data(message.utf8).base64EncodedString())\007'
          printf '\033]7501;state=clear:id=bad//id\007'
          printf '\033]7501;state=blocked:kind=permission:progress=40:id=build/test:title=UGxhbg==:msg=QXBwbHk/\033\\'
      else
          printf '\033]7501;state=error:id=query\007'
      fi
      """#
    // Ghostty's login wrapper execs the first command. Keep the entire fixture in one shell.
    let quoted = command.replacingOccurrences(of: "'", with: "'\\''")
    try view.start(runtime, command: "/bin/sh -c '\(quoted)'")
    for _ in 0..<200 {
      if view.statuses.records.last?.state == .blocked
        || view.statuses.records.last?.state == .error
      {
        break
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    if view.statuses.records.isEmpty, let surface = view.surface {
      var text = ghostty_text_s()
      let selection = ghostty_selection_s(
        top_left: .init(
          tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
        bottom_right: .init(
          tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0),
        rectangle: false)
      if ghostty_surface_read_text(surface, selection, &text) {
        defer { ghostty_surface_free_text(surface, &text) }
        XCTFail(text.text.map { String(cString: $0) } ?? "No output")
      }
    }
    let version = String(cString: try XCTUnwrap(ghostty_info().version))
    XCTAssertEqual(window.title, "ghostty \(version)")
    XCTAssertEqual(
      view.statuses.records,
      [
        .init(state: .working, id: "build", app: "make", message: message),
        .init(
          state: .blocked, id: "build/test", kind: "permission", progress: 40, title: "Plan",
          message: "Apply?"),
      ])
    XCTAssertEqual(window.subtitle, "Plan · Needs permission 40% · Apply?")
    let bundle = Bundle(for: Self.self)
    for file in [
      "terminfo/78/xterm-ghostty", "ghostty/shell-integration/zsh/ghostty-integration",
      "ghostty/themes",
    ] {
      let resources = try XCTUnwrap(bundle.resourceURL)
      XCTAssertTrue(
        FileManager.default.fileExists(atPath: resources.appendingPathComponent(file).path), file)
    }
  }
}
