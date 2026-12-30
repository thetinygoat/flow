import AppKit
import XCTest

final class TerminalHostTests: XCTestCase {
  @MainActor
  func testCommandKeyUpReachesTheFocusedTerminal() throws {
    final class RecordingView: TerminalInputView {
      var focused = false
      override var isFocused: Bool { focused }
      var releases = 0
      override func keyUp(with event: NSEvent) { releases += 1 }
    }
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let view = RecordingView(frame: window.frame)
    window.contentView = view
    XCTAssertTrue(window.makeFirstResponder(view))
    let release = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyUp, location: .zero, modifierFlags: .command, timestamp: 1,
        windowNumber: window.windowNumber, context: nil, characters: "a",
        charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
    NSApp.sendEvent(release)
    XCTAssertEqual(view.releases, 0)
    view.focused = true
    NSApp.sendEvent(release)
    XCTAssertEqual(view.releases, 1)
    window.contentView = nil
    NSApp.sendEvent(release)
    XCTAssertEqual(view.releases, 1)
  }

  @MainActor
  func testTerminalRegistersForFileDropsOnlyWhileAttached() {
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let view = TerminalInputView(frame: window.frame)
    window.contentView?.addSubview(view)
    XCTAssertTrue(view.registeredDraggedTypes.contains(.fileURL))
    view.removeFromSuperview()
    XCTAssertTrue(view.registeredDraggedTypes.isEmpty)
  }

  func testFilePasteUsesTheEscapedPathInsteadOfTheDisplayName() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let file = NSPasteboardItem()
    file.setString("file:///tmp/my%20file.txt", forType: .fileURL)
    file.setString("my file.txt", forType: .string)
    XCTAssertTrue(board.writeObjects([file]))
    XCTAssertEqual(board.ghosttyData(forMime: "text/plain"), Data(#"/tmp/my\ file.txt"#.utf8))
  }

  func testTerminalUsageDescriptionsInBuiltApp() throws {
    let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let app = try XCTUnwrap(
      ["Flow Debug.app", "Flow.app"].compactMap {
        Bundle(url: products.appendingPathComponent($0))
      }.first)
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent()
    let project = try String(
      contentsOf: root.appendingPathComponent(
        "Vendor/ghostty/macos/Ghostty.xcodeproj/project.pbxproj"),
      encoding: .utf8)
    let matches = project.matches(of: #/INFOPLIST_KEY_(NS\w+UsageDescription)\s*=/#)
    let keys = Set(matches.map { String($0.1) })
    XCTAssertFalse(keys.isEmpty)
    for key in keys {
      let value = app.object(forInfoDictionaryKey: key) as? String
      XCTAssertTrue(value?.contains("Flow") == true, key)
    }
  }
}
