import AppKit

/// The window has no title bar of its own. Its top row is shared by the
/// sidebar and the panes' headers, with the window buttons at the top of the
/// sidebar, centred on the first row of headers.
enum WindowChrome {
    /// The window draws its own border inside its frame. What sits against
    /// the window's edge keeps a gap clear of that border rather than of the
    /// frame, or it looks closer to the edge than to its neighbours. The
    /// border fades out over half a point more than its own width.
    static let borderWidth: CGFloat = 1.5
    static let margin = PaneTreeView.gap + borderWidth
    static let rowHeight = 2 * (margin + PaneCardView.headerHeight / 2)
    /// Where the close button starts: as far from the window's edge as the
    /// 14pt buttons are from its top.
    static let windowButtonsLeading = rowHeight / 2 - 7
}

extension NSWindow {
    /// AppKit has no public way to make the title bar taller or to move the
    /// window buttons, so private properties are used where AppKit has them.
    /// Without them the buttons stay where AppKit puts them, above the
    /// middle of the row.
    func placeWindowButtons() {
        guard let frameView = contentView?.superview,
            frameView.responds(to: NSSelectorFromString("setCustomTitlebarHeight:")),
            responds(to: NSSelectorFromString("setStandardWindowButtonGroupOffset:")),
            let close = standardWindowButton(.closeButton)
        else { return }
        frameView.setValue(WindowChrome.rowHeight, forKey: "customTitlebarHeight")
        setValue(NSValue(point: .zero), forKey: "standardWindowButtonGroupOffset")
        frameView.layoutSubtreeIfNeeded()
        let shift = WindowChrome.windowButtonsLeading - close.convert(close.bounds, to: nil).minX
        setValue(NSValue(point: NSPoint(x: shift, y: 0)), forKey: "standardWindowButtonGroupOffset")
        frameView.layoutSubtreeIfNeeded()
    }

    /// Where the window buttons end, for the row's own buttons to start after.
    var windowButtonsMaxX: CGFloat {
        guard let zoom = standardWindowButton(.zoomButton) else { return 0 }
        return zoom.convert(zoom.bounds, to: nil).maxX
    }

    /// For parts of the window that stand in for its title bar: a drag moves
    /// the window and a double-click does what System Settings says a title
    /// bar double-click does.
    func titlebarMouseDown(_ event: NSEvent) {
        guard event.clickCount != 2 else {
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
            case "Minimize": performMiniaturize(nil)
            case "None": break
            default: performZoom(nil)
            }
            return
        }
        // In the title bar of a window whose title is hidden, AppKit moves the
        // window itself rather than leaving it to the window server, and when
        // the window crosses onto another display it lands far from the
        // pointer. There the window follows the pointer from here instead.
        guard event.locationInWindow.y > contentLayoutRect.maxY else { return performDrag(with: event) }
        let start = NSEvent.mouseLocation
        let origin = frame.origin
        while let next = nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
            let mouse = NSEvent.mouseLocation
            setFrameOrigin(NSPoint(x: origin.x + mouse.x - start.x, y: origin.y + mouse.y - start.y))
        }
    }
}

/// Empty chrome that moves the window, like a title bar.
class TitlebarView: NSView {
    override func mouseDown(with event: NSEvent) {
        guard let window else { return super.mouseDown(with: event) }
        window.titlebarMouseDown(event)
    }
}
