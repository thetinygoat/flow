import AppKit
import XCTest

@MainActor
final class ClipboardConfirmationTests: XCTestCase {
    private var answers: [Bool] = []
    private var window: NSWindow!

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        answers = []
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
    }

    override func tearDown() {
        window.attachedSheet.map { window.endSheet($0) }
        window.close()
        window = nil
        super.tearDown()
    }

    private func spin(_ seconds: TimeInterval = 0.05) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func ask() -> ClipboardConfirmationSheet? {
        ClipboardConfirmation.ask(.read, contents: "hello", in: window) { [weak self] in self?.answers.append($0) }
    }

    func testAnswersOnceWhenAnsweredTwice() throws {
        let sheet = try XCTUnwrap(ask())
        sheet.answer(true)
        sheet.answer(false)
        spin()
        XCTAssertEqual(answers, [true])
    }

    func testDeniesWhenTheSheetEndsWithoutAnAnswer() throws {
        let sheet = try XCTUnwrap(ask())
        window.endSheet(sheet.window)
        spin()
        sheet.answer(true)
        spin()
        XCTAssertEqual(answers, [false])
    }

    func testDeniesWhenTheWindowClosesWithTheSheetUp() throws {
        let sheet = try XCTUnwrap(ask())
        window.close()
        spin()
        sheet.answer(true)
        spin()
        XCTAssertEqual(answers, [false])
    }

    func testRefusesASecondRequestLater() throws {
        let first = try XCTUnwrap(ask())
        XCTAssertNil(ask())
        XCTAssertEqual(answers, [], "a refusal must not answer inside the callback that asked")
        spin()
        XCTAssertEqual(answers, [false])
        first.answer(true)
        spin()
        XCTAssertEqual(answers, [false, true])
    }

    func testRefusesWithoutAWindow() {
        XCTAssertNil(ClipboardConfirmation.ask(.write, contents: "", in: nil) { [weak self] in self?.answers.append($0) })
        XCTAssertEqual(answers, [])
        spin()
        XCTAssertEqual(answers, [false])
    }

    func testSummaryOfAnImageNamesItsTypeAndSize() {
        let contents = [ClipboardContent(mime: "image/png", data: Data(count: 42))]
        XCTAssertEqual(ClipboardContent.summary(contents), "image/png (42 bytes)")
    }

    func testSummaryPrefersText() {
        let contents = [ClipboardContent(mime: "image/png", data: Data(count: 4)), ClipboardContent(mime: "text/plain", data: Data("hi".utf8))]
        XCTAssertEqual(ClipboardContent.summary(contents), "hi")
    }
}
