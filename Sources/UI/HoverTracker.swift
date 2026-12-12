import AppKit

/// Whether the pointer is over a view while its window is key. The view
/// keeps it; the tracking area follows the view's visible part by itself.
final class HoverTracker: NSResponder {
    private(set) var isHovered = false {
        didSet { if isHovered != oldValue { onChange() } }
    }
    private var onChange: () -> Void = {}

    func track(_ view: NSView, onChange: @escaping () -> Void) {
        self.onChange = onChange
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
}
