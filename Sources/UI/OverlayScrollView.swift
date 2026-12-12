import AppKit

/// A vertical scroll view whose scroller stays an overlay. A connected mouse
/// switches the system to always-visible scrollers, which would take width
/// from what it shows.
class OverlayScrollView: NSScrollView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        hasVerticalScroller = true
        autohidesScrollers = true
        drawsBackground = false
        scrollerStyle = .overlay
        // A selector observer is dropped by NotificationCenter when the view goes.
        NotificationCenter.default.addObserver(
            self, selector: #selector(keepOverlay), name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func keepOverlay() {
        scrollerStyle = .overlay
    }
}
