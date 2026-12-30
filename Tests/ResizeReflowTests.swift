import AppKit
import GhosttyKit
import XCTest

/// Resizes a running terminal narrower, wider and back, and checks what
/// libghostty then holds: the text, how each line is laid out in rows, the
/// scrollback, the cursor, and the size the shell sees.
///
/// The shell prints fixed content and waits, so nothing redraws when the size
/// changes. Everything is read with `ghostty_surface_read_text` and
/// `ghostty_surface_size`. Nothing depends on what is drawn.
@MainActor
final class ResizeReflowTests: XCTestCase {
  private static let digits = String(repeating: "0123456789", count: 20)
  private static let wide = String(repeating: "一二三四五六七八九十", count: 4)
  private static let numbered = (1...60).map { String(format: "line %03d", $0) }
  /// Short lines, a blank line, one long line, and two lines of double-width
  /// characters, the second pushed one cell over so they meet the edge differently.
  private static let lines =
    numbered + ["alpha", "", "beta", digits, wide, "a" + wide, "END"]

  private struct Screen {
    let surface: ghostty_surface_t

    @MainActor var columns: Int { Int(ghostty_surface_size(surface).columns) }
    @MainActor var rows: Int { Int(ghostty_surface_size(surface).rows) }

    @MainActor
    private func read(_ from: ghostty_point_s, _ to: ghostty_point_s) -> [String]? {
      let selection = ghostty_selection_s(top_left: from, bottom_right: to, rectangle: false)
      var text = ghostty_text_s()
      guard ghostty_surface_read_text(surface, selection, &text) else { return nil }
      defer { ghostty_surface_free_text(surface, &text) }
      guard let bytes = text.text else { return [] }
      let all = bytes.withMemoryRebound(to: UInt8.self, capacity: Int(text.text_len)) {
        String(decoding: UnsafeBufferPointer(start: $0, count: Int(text.text_len)), as: UTF8.self)
      }
      return Self.trimmed(all.split(separator: "\n", omittingEmptySubsequences: false))
    }

    /// Without trailing spaces, and without the blank rows below the text.
    private static func trimmed(_ lines: [Substring]) -> [String] {
      var lines = lines.map { line -> String in
        var line = line
        while line.last == " " { line.removeLast() }
        return String(line)
      }
      while lines.last == "" { lines.removeLast() }
      return lines
    }

    /// Scrollback and screen together, as lines. A line that wraps is one line.
    @MainActor var lines: [String] {
      read(
        .init(tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
        .init(tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0))
        ?? []
    }

    /// Grid rows read one at a time, so a wrapped line is several entries.
    /// Ghostty clamps an exact point's row to the height of the screen, so this
    /// reaches the active screen and the first screenful of scrollback only.
    @MainActor
    private func gridRows(_ tag: ghostty_point_tag_e) -> [String] {
      let last = UInt32(columns - 1)
      var result: [Substring] = []
      for y in 0..<UInt32(rows) {
        guard
          let row = read(
            .init(tag: tag, coord: GHOSTTY_POINT_COORD_EXACT, x: 0, y: y),
            .init(tag: tag, coord: GHOSTTY_POINT_COORD_EXACT, x: last, y: y))
        else { break }
        result.append(Substring(row.first ?? ""))
      }
      var rows = Self.trimmed(result)
      // A wide character that doesn't fit leaves a spacer in the last cell and
      // starts the next row. A read that ends on the spacer returns it as well.
      for index in rows.indices.dropLast() {
        let overflows = ResizeReflowTests.cells(rows[index]) > columns
        if overflows, rows[index].last == rows[index + 1].first { rows[index].removeLast() }
      }
      return rows
    }

    @MainActor var activeRows: [String] { gridRows(GHOSTTY_POINT_ACTIVE) }
    @MainActor var topOfScrollback: [String] { gridRows(GHOSTTY_POINT_SURFACE) }
  }

  /// Cells a string takes: two for each of the test's wide characters.
  private static func cells(_ text: String) -> Int {
    text.unicodeScalars.reduce(0) { $0 + ($1.isASCII ? 1 : 2) }
  }

  /// How Ghostty must split `line` at this width. A wide character that would
  /// straddle the edge moves whole to the next row.
  private static func wrapped(_ line: String, columns: Int) -> [String] {
    var rows = [""]
    var used = 0
    for character in line {
      let width = cells(String(character))
      if used + width > columns {
        rows.append("")
        used = 0
      }
      rows[rows.count - 1].append(character)
      used += width
    }
    return rows
  }

  /// Where two lists first differ, with both entries. Nil when they are equal.
  private static func difference(_ actual: [String], _ expected: [String]) -> String? {
    guard actual != expected else { return nil }
    let index = zip(actual, expected).enumerated().first { $0.element.0 != $0.element.1 }?.offset
    let at = index ?? min(actual.count, expected.count)
    return "\(actual.count) entries, expected \(expected.count). At \(at): "
      + "\(actual.indices.contains(at) ? actual[at] : "nothing"), "
      + "expected \(expected.indices.contains(at) ? expected[at] : "nothing")"
  }

  private func eventually(
    _ description: @autoclosure () -> String, file: StaticString = #filePath, line: UInt = #line,
    _ predicate: () -> Bool
  ) async throws {
    for _ in 0..<150 {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(predicate(), "Timed out waiting for \(description())", file: file, line: line)
  }

  private func check(
    _ screen: Screen, _ step: String, expecting changed: [String]? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let lines = changed ?? Self.lines
    let columns = screen.columns
    let bottom = lines.suffix(lines.count - Self.numbered.count).flatMap {
      Self.wrapped($0, columns: columns)
    }
    XCTAssertLessThanOrEqual(bottom.count, screen.rows, step, file: file, line: line)
    try await eventually("\(step): the grid at \(columns) columns", file: file, line: line) {
      screen.lines == lines && Array(screen.activeRows.suffix(bottom.count)) == bottom
    }
    XCTAssertNil(
      Self.difference(screen.lines, lines), "\(step): text at \(columns) columns", file: file,
      line: line)

    // The wrapped lines sit at the bottom of the active screen, split where they should be.
    let active = screen.activeRows
    XCTAssertNil(
      Self.difference(Array(active.suffix(bottom.count)), bottom),
      "\(step): rows at \(columns) columns", file: file, line: line)
    XCTAssertTrue(
      active.allSatisfy { Self.cells($0) <= columns }, "\(step): a row is wider than the grid",
      file: file, line: line)

    // The numbered lines that scrolled off are still there, from the first one.
    let top = screen.topOfScrollback
    XCTAssertFalse(top.isEmpty, "\(step): no scrollback", file: file, line: line)
    XCTAssertNil(
      Self.difference(top, Array(Self.numbered.prefix(top.count))),
      "\(step): scrollback at \(columns) columns", file: file, line: line)
  }

  func testTextReflowsWhenTheTerminalIsResized() async throws {
    _ = NSApplication.shared
    let runtime = try await GhosttyRuntime()
    let frame = NSRect(x: 0, y: 0, width: 600, height: 420)
    let window = NSWindow(
      contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    let view = TerminalView(frame: frame)
    window.isReleasedWhenClosed = false
    window.contentView = view
    defer {
      view.stop()
      window.close()
    }
    // One printf per line, then wait. A second Return asks the shell for its size.
    let script =
      Self.lines.dropLast().map { "printf '%s\\n' '\($0)'" }.joined(separator: "\n")
      + "\nprintf END\nread -r typed\nstty size\nread -r done"
    let quoted = script.replacingOccurrences(of: "'", with: "'\\''")
    try view.start(runtime, command: "/bin/sh -c '\(quoted)'")
    let screen = Screen(surface: try XCTUnwrap(view.surface))
    // Sized in points from the measured cell, so the column counts are the
    // same on any display. Ghostty pads the grid by two points on each side.
    let cell = view.convertFromBacking(
      NSSize(width: Double(ghostty_surface_size(screen.surface).cell_width_px), height: 0)
    ).width
    func resize(columns: Int) async throws {
      window.setContentSize(
        NSSize(width: CGFloat(columns) * cell + 4 + cell / 2, height: frame.height))
      try await eventually("\(columns) columns, not \(screen.columns)") {
        screen.columns == columns
      }
    }

    let (narrow, start, wide) = (29, 74, 112)
    try await resize(columns: start)
    try await check(screen, "at the starting size")
    let startingRows = screen.activeRows

    // Narrower, to an odd width so a wide character meets the edge.
    try await resize(columns: narrow)
    try await check(screen, "narrower")

    // Wider than it started.
    try await resize(columns: wide)
    try await check(screen, "wider")

    // Back where it started, the rows are what they were.
    try await resize(columns: start)
    try await check(screen, "back at the starting size")
    XCTAssertEqual(screen.activeRows, startingRows)

    // The cursor stayed at the end of the last line through every reflow.
    try await resize(columns: narrow)
    ghostty_surface_text(screen.surface, "X", 1)
    let typed = Array(Self.lines.dropLast()) + ["ENDX"]
    try await check(screen, "typing after the last resize", expecting: typed)

    // The shell was told the size the grid has now.
    ghostty_surface_text(screen.surface, "\r", 1)
    let size = "\(screen.rows) \(screen.columns)"
    try await check(screen, "the shell's own size", expecting: typed + [size])
  }
}
