import AppKit
import XCTest

extension TerminalSessionTests {
  private var unbracketedReader: String {
    reader + "\n" + #"printf '\033[?2004l\033]2;ready\007'"#
  }

  func testSecondRequestBehindASheetIsAnsweredOnceAndTheFirstSurvives() async throws {
    try await withShell(unbracketedReader + "\nreceive 3\nreceive 1\nreceive 1") {
      window, view, surface in
      try await waitFor("unbracketed mode") { window.title == "ready" }
      paste("a\nb", into: surface)
      let sheet = try XCTUnwrap(window.attachedSheet)
      sheet.alphaValue = 0
      XCTAssertEqual(view.pendingClipboardRequests.count, 1)
      let first = try XCTUnwrap(view.pendingClipboardRequests.first)

      // Ghostty gives each request its own state, so both are pending at once.
      paste("c\nd", into: surface)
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
      paste("e\nf", into: surface)
      let later = try XCTUnwrap(window.attachedSheet)
      later.alphaValue = 0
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
    try await withShell(unbracketedReader + "\nreceive 1") { window, view, surface in
      try await waitFor("unbracketed mode") { window.title == "ready" }
      paste("a\nb", into: surface)
      let sheet = try XCTUnwrap(window.attachedSheet)
      sheet.alphaValue = 0
      paste("c\nd", into: surface)
      XCTAssertEqual(view.pendingClipboardRequests.count, 2)

      // The second request's denial is still queued, and the sheet is still up.
      view.stop()
      XCTAssertTrue(view.pendingClipboardRequests.isEmpty)
      XCTAssertNil(view.surface)
      // Let the queued denial run before the original sheet completes.
      await Task.yield()
      window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
      try await waitFor("sheet dismissal") { window.attachedSheet == nil }
      XCTAssertTrue(view.pendingClipboardRequests.isEmpty)
    }
  }
}
