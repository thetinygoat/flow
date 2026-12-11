import AppKit

/// The window has no title bar of its own. Its top row is shared by the
/// sidebar and the panes' headers, with the window buttons at the top of the
/// sidebar, centred on the first row of headers.
enum WindowChrome {
    static let rowHeight = 2 * (PaneTreeView.gap + PaneCardView.headerHeight / 2)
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
              let close = standardWindowButton(.closeButton) else { return }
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
        performDrag(with: event)
    }
}

/// Empty chrome that moves the window, like a title bar.
class TitlebarView: NSView {
    override func mouseDown(with event: NSEvent) {
        guard let window else { return super.mouseDown(with: event) }
        window.titlebarMouseDown(event)
    }
}
