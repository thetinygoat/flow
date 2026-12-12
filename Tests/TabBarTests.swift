import AppKit
import XCTest

@MainActor
final class TabBarTests: XCTestCase, @preconcurrency TabBarViewDelegate {
    private var selected: [Int] = []
    private var closed: [Int] = []

    func tabBar(_ tabBar: TabBarView, didSelectTabAt index: Int) { selected.append(index) }
    func tabBar(_ tabBar: TabBarView, didCloseTabAt index: Int) { closed.append(index) }

    func testStatusAndSelectionKeepTheTabStripHeight() {
        let tabs = TabBarView()
        let content = NSView()
        let root = NSStackView(views: [tabs, content])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 0
        tabs.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        content.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        content.setContentHuggingPriority(.defaultLow, for: .vertical)
        tabs.setContentHuggingPriority(.required, for: .vertical)
        root.frame = NSRect(x: 0, y: 0, width: 1000, height: 500)
        let titles = ["Create command palette branch", "Suppress false approval alerts"]
        let states: [([AgentIndicator?], Int)] = [
            ([nil, nil], 1), ([nil, .working], 1), ([.working, .waiting], 0),
            ([.done, nil], 1), ([nil, nil], 0),
        ]
        for (indicators, selected) in states {
            tabs.reload(zip(titles, indicators).map { TabBarItem(title: $0, indicator: $1) }, selectedIndex: selected)
            root.layoutSubtreeIfNeeded()
            XCTAssertEqual(tabs.frame.height, TabBarView.height)
            let items = (tabs.subviews.first as! NSStackView).arrangedSubviews
            XCTAssertEqual(items.count, 2)
            for item in items { XCTAssertEqual(item.frame.height, TabBarView.height) }
            XCTAssertEqual(content.frame.height, root.bounds.height - TabBarView.height)
        }
    }

    /// The button is disabled while hidden, and a disabled button passes the
    /// click on to the tab.
    func testTheHiddenCloseButtonOfAnUnselectedTabSelectsIt() throws {
        let tabs = TabBarView(frame: NSRect(x: 0, y: 0, width: 600, height: TabBarView.height))
        tabs.delegate = self
        tabs.reload([TabBarItem(title: "one"), TabBarItem(title: "two")], selectedIndex: 0)
        tabs.layoutSubtreeIfNeeded()
        let items = (tabs.subviews.first as! NSStackView).arrangedSubviews
        func button(in view: NSView) -> NSButton? {
            view.subviews.lazy.compactMap { ($0 as? NSButton) ?? button(in: $0) }.first
        }
        let second = items[1]
        let close = try XCTUnwrap(button(in: second))
        let center = close.convert(NSPoint(x: close.bounds.midX, y: close.bounds.midY), to: tabs)
        let hit = try XCTUnwrap(tabs.hitTest(tabs.convert(center, to: tabs.superview)) as? NSButton)
        XCTAssertFalse(hit.isEnabled)
        let event = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: center, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1))
        hit.mouseDown(with: event)
        XCTAssertEqual(selected, [1])
        XCTAssertEqual(closed, [])

        let firstClose = try XCTUnwrap(button(in: items[0]))
        let firstCenter = firstClose.convert(NSPoint(x: firstClose.bounds.midX, y: firstClose.bounds.midY), to: tabs)
        XCTAssertTrue(tabs.hitTest(tabs.convert(firstCenter, to: tabs.superview)) is NSButton, "the selected tab's button still closes it")
    }
}
