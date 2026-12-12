import AppKit
import XCTest

@MainActor
final class AgentMarkViewTests: XCTestCase {
    private func window(with view: NSView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        return window
    }

    func testAHiddenMarkDoesNotSpin() throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "Reduce Motion is on")
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let mark = AgentMarkView()
        container.addSubview(mark)
        container.isHidden = true
        let window = window(with: container)
        defer { window.close() }
        mark.indicator = .working
        XCTAssertFalse(mark.isSpinning)
        container.isHidden = false
        XCTAssertTrue(mark.isSpinning)
        container.isHidden = true
        XCTAssertFalse(mark.isSpinning)
    }

    /// A smooth spin has WindowServer composite the whole screen for every
    /// frame of the display, which ran the GPU hot.
    func testTheSpinAsksForAFewFramesASecond() throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "Reduce Motion is on")
        let mark = AgentMarkView()
        let window = window(with: mark)
        defer { window.close() }
        mark.indicator = .working
        let spin = try XCTUnwrap(mark.spin as? CAKeyframeAnimation)
        XCTAssertEqual(spin.calculationMode, .discrete)
        let framesPerSecond = Double(try XCTUnwrap(spin.values).count) / spin.duration
        XCTAssertLessThanOrEqual(framesPerSecond, 6)
        XCTAssertEqual(spin.repeatCount, .infinity)
    }

    /// Marks that began at different moments would each ask for their own frames.
    func testEveryMarkStepsAtTheSameMoments() throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "Reduce Motion is on")
        let mark = AgentMarkView()
        let window = window(with: mark)
        defer { window.close() }
        mark.indicator = .working
        let begin = try XCTUnwrap(mark.spin).beginTime
        XCTAssertGreaterThan(begin, 0, "on the clock, not from when the mark began")
        let periods = begin / AgentMarkView.spinPeriod
        XCTAssertEqual(periods, periods.rounded(), accuracy: 0.001)
    }

    func testTheBadgeIsMadeOnlyWhenItShows() {
        let mark = AgentMarkView()
        mark.indicator = .working
        mark.indicator = nil
        XCTAssertFalse(mark.subviews.contains { $0 is NSGlassEffectView })
        mark.indicator = .waiting
        XCTAssertEqual(mark.subviews.filter { $0 is NSGlassEffectView }.count, 1)
        mark.indicator = .done
        mark.indicator = nil
        XCTAssertEqual(mark.subviews.filter { $0 is NSGlassEffectView }.count, 1, "made once")
        XCTAssertTrue(mark.subviews.first { $0 is NSGlassEffectView }?.isHidden == true)
    }
}
