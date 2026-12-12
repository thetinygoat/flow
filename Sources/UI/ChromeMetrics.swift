import AppKit

/// The sizes the window's chrome is built from. The sidebar, the panes, the
/// tab bar and the palette all take theirs from here, so they line up.
enum ChromeMetrics {
    /// Between neighbouring panes, where the divider is, and between the
    /// panes and the sidebar. At the window's edges it is a margin instead.
    static let gap: CGFloat = 5
    /// The window draws its own border inside its frame. What sits against
    /// the window's edge keeps a gap clear of that border rather than of the
    /// frame, or it looks closer to the edge than to its neighbours. The
    /// border fades out over half a point more than its own width.
    static let borderWidth: CGFloat = 1.5
    static let margin = gap + borderWidth
    /// A pane's header, and the tab bar.
    static let headerHeight: CGFloat = 28
    /// Between a header's edges and what it shows.
    static let headerPadding: CGFloat = 8
    /// The window's top row, which the sidebar shares with the first row of
    /// headers.
    static let rowHeight = 2 * (margin + headerHeight / 2)
    /// A pane's corners: concentric with the window's own, a margin further in.
    static let cornerRadius: CGFloat = 16 - margin
    /// A row in the sidebar or the palette.
    static let listRowHeight: CGFloat = 44
    /// A sidebar row with a branch line under its name.
    static let tallListRowHeight: CGFloat = 58
    /// A selected sidebar row or tab.
    static let selectionCornerRadius: CGFloat = 8
}

extension NSView {
    /// One device pixel, in points.
    var hairlineWidth: CGFloat { 1 / (window?.backingScaleFactor ?? 2) }
}
