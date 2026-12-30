import AppKit
import GhosttyKit
import XCTest

/// Runs Vim with `mouse=a` in a real embedded terminal and checks where AppKit
/// mouse events put its cursor and its view. Vim reports its own state through
/// the window title, so nothing here reads pixels or a selection.
///
/// Vim starts with no configuration, swap file or viminfo, and its 500 numbered
/// lines exist only in memory. The events are built and handed to the view
/// directly. None is posted to the system.
@MainActor
final class VimMouseTests: XCTestCase {
  private struct Vim: Equatable {
    var line: Int
    var column: Int
    var top: Int
    var ttymouse: String

    /// The title Vim was told to keep: cursor line, cursor column, first visible line, ttymouse.
    init?(title: String) {
      let fields = title.split(separator: ",", omittingEmptySubsequences: false)
      guard fields.count == 4, let line = Int(fields[0].drop { !$0.isNumber }),
        let column = Int(fields[1]), let top = Int(fields[2])
      else { return nil }
      (self.line, self.column, self.top, ttymouse) = (line, column, top, String(fields[3]))
    }
  }

  private struct Terminal {
    let window: NSWindow
    let view: TerminalView
    let cell: NSSize
    let rows: Int

    @MainActor var vim: Vim? { Vim(title: window.title) }

    /// The middle of a cell, in window coordinates. Ghostty pads the grid by two points.
    @MainActor
    private func event(_ type: NSEvent.EventType, row: Int, column: Int) throws -> NSEvent {
      let point = NSPoint(
        x: 2 + (CGFloat(column) + 0.5) * cell.width,
        y: view.bounds.height - 2 - (CGFloat(row) + 0.5) * cell.height)
      return try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: view.convert(point, to: nil), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    @MainActor
    func click(row: Int, column: Int, movingFirst: Bool = true) throws {
      if movingFirst { view.mouseMoved(with: try event(.mouseMoved, row: row, column: column)) }
      view.mouseDown(with: try event(.leftMouseDown, row: row, column: column))
      view.mouseUp(with: try event(.leftMouseUp, row: row, column: column))
    }

    /// A wheel notch when `precise` is false, or trackpad travel in points.
    @MainActor
    func scroll(_ amount: Int32, precise: Bool) throws {
      let event = try XCTUnwrap(
        CGEvent(
          scrollWheelEvent2Source: nil, units: precise ? .pixel : .line, wheelCount: 1,
          wheel1: amount, wheel2: 0, wheel3: 0))
      view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
    }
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

  private func withVim(_ check: (Terminal) async throws -> Void) async throws {
    _ = NSApplication.shared
    let runtime = try GhosttyRuntime()
    let frame = NSRect(x: 0, y: 0, width: 600, height: 320)
    let window = NSWindow(
      contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    let view = TerminalView(frame: frame)
    window.isReleasedWhenClosed = false
    window.contentView = view
    defer {
      view.stop()
      window.close()
    }
    // Each line is shorter than the terminal is wide, so a row is a line.
    let script = #"""
      exec /usr/bin/vim -u NONE -i NONE -n -N \
        --cmd "set mouse=a belloff=all title" \
        --cmd "set titlestring=%{line('.')},%{col('.')},%{line('w0')},%{&ttymouse}" \
        -c "let g:text = '%04d abcdefghijklmnopqrstuvwxyz'" \
        -c "call setline(1, map(range(1, 500), 'printf(g:text, v:val)'))" \
        -c "set nomodified"
      """#
    try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: "/usr/bin/vim"), "No Vim")
    let quoted = script.replacingOccurrences(of: "'", with: "'\\''")
    try view.start(runtime, command: "/bin/sh -c '\(quoted)'")
    let size = ghostty_surface_size(try XCTUnwrap(view.surface))
    let terminal = Terminal(
      window: window, view: view,
      cell: view.convertFromBacking(
        NSSize(width: Double(size.cell_width_px), height: Double(size.cell_height_px))),
      rows: Int(size.rows))
    // Vim picks SGR mouse reports once the terminal has answered its version query.
    try await waitFor("Vim with SGR mouse reports") {
      terminal.vim == Vim(title: "1,1,1,sgr")
    }
    try await check(terminal)
  }

  func testClickPutsTheCursorOnTheClickedCell() async throws {
    try await withVim { terminal in
      // The last row is Vim's command line, so the text ends one row above it.
      for (row, column) in [(3, 7), (0, 0), (10, 30), (terminal.rows - 2, 12), (0, 30)] {
        try terminal.click(row: row, column: column)
        try await waitFor("cursor on row \(row), column \(column): \(terminal.window.title)") {
          terminal.vim?.line == row + 1 && terminal.vim?.column == column + 1
        }
        XCTAssertEqual(terminal.vim?.top, 1)
      }
    }
  }

  /// AppKit can deliver a click with no mouseMoved before it.
  func testClickWithoutAMoveUsesItsOwnPosition() async throws {
    try await withVim { terminal in
      try terminal.click(row: 2, column: 4)
      try await waitFor("first click") { terminal.vim?.line == 3 && terminal.vim?.column == 5 }
      try terminal.click(row: 9, column: 21, movingFirst: false)
      try await waitFor("click with no move: \(terminal.window.title)") {
        terminal.vim?.line == 10 && terminal.vim?.column == 22
      }
    }
  }

  func testWheelMovesTheViewAndLaterClicksFollowIt() async throws {
    try await withVim { terminal in
      try terminal.click(row: 4, column: 0)
      try await waitFor("pointer over the text") { terminal.vim?.line == 5 }

      // Vim scrolls three lines for each wheel report it receives.
      try terminal.scroll(-1, precise: false)
      try await waitFor("wheel down: \(terminal.window.title)") { (terminal.vim?.top ?? 1) > 1 }
      let notch = try XCTUnwrap(terminal.vim).top - 1
      XCTAssertEqual(notch % 3, 0, "\(notch) lines for one notch")
      try terminal.scroll(-2, precise: false)
      try await waitFor("two more notches: \(terminal.window.title)") {
        terminal.vim?.top == 1 + 3 * notch
      }
      try terminal.scroll(1, precise: false)
      try await waitFor("one notch back: \(terminal.window.title)") {
        terminal.vim?.top == 1 + 2 * notch
      }

      // A trackpad reports distance. Five rows of travel is at least one report.
      let before = try XCTUnwrap(terminal.vim).top
      let travel = Int32(terminal.cell.height * 5)
      try terminal.scroll(-travel, precise: true)
      try await waitFor("trackpad down: \(terminal.window.title)") {
        (terminal.vim?.top ?? 0) > before
      }
      let moved = try XCTUnwrap(terminal.vim).top - before
      XCTAssertEqual(moved % 3, 0, "\(moved) lines for \(travel) points")
      try terminal.scroll(travel, precise: true)
      try await waitFor("trackpad back: \(terminal.window.title)") { terminal.vim?.top == before }

      // A click after scrolling lands on the line now under that row.
      try terminal.click(row: 6, column: 9)
      try await waitFor("click in the scrolled view: \(terminal.window.title)") {
        terminal.vim?.line == before + 6 && terminal.vim?.column == 10
      }
      XCTAssertEqual(terminal.vim?.top, before)
    }
  }
}
