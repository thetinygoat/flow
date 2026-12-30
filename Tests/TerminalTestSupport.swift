import AppKit
import XCTest

// The test runner is a background process. Give the terminal focus without taking
// the user's key window or delivering keystrokes to another app.
final class TerminalTestWindow: TerminalWindow {
  private(set) var windowDrags = 0
  override func performDrag(with event: NSEvent) { windowDrags += 1 }
  private(set) var windowZooms = 0
  override func performZoom(_ sender: Any?) { windowZooms += 1 }

  var simulateVisible = false
  override var occlusionState: NSWindow.OcclusionState {
    simulateVisible ? [.visible] : super.occlusionState
  }
  var focused = false
  override var isKeyWindow: Bool { focused }
}

extension XCTestCase {
  @MainActor
  func waitFor(
    _ description: String, file: StaticString = #filePath, line: UInt = #line,
    _ predicate: () -> Bool
  ) async throws {
    for _ in 0..<150 {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(predicate(), "Timed out waiting for \(description)", file: file, line: line)
  }
}
