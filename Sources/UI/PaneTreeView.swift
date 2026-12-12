import AppKit

@MainActor
protocol PaneTreeViewDelegate: AnyObject {
    func paneTree(_ view: PaneTreeView, split surface: TerminalSurfaceView, direction: SplitDirection)
    func paneTree(_ view: PaneTreeView, toggleZoomOf surface: TerminalSurfaceView)
    func paneTree(_ view: PaneTreeView, close surface: TerminalSurfaceView)
}

/// Renders a tab's pane tree as cards in nested split views, on the backdrop
/// that shows around and between them. Rebuilt whenever the tree's structure
/// changes; divider drags write their ratio back into the tree.
final class PaneTreeView: NSView {
    /// Between neighbouring panes, where the divider is, and between the
    /// panes and the sidebar. At the window's edges it is a margin instead.
    static let gap: CGFloat = 5
    weak var delegate: PaneTreeViewDelegate?
    var colors: WindowColors? {
        didSet { cards.values.forEach { $0.colors = colors } }
    }
    /// Room around the panes, with the tab bar laid over this view above
    /// them when there is one.
    var insets = NSEdgeInsets(
        top: WindowChrome.margin, left: WindowChrome.margin,
        bottom: WindowChrome.margin, right: WindowChrome.margin)
    {
        didSet { if !NSEdgeInsetsEqual(insets, oldValue) { needsLayout = true } }
    }
    var titlebarInset: CGFloat = 0 {
        didSet { cards.values.forEach { $0.titlebarInset = titlebarInset } }
    }
    /// False while the tab bar holds the window's top row, so no pane is in it.
    var reachesTitlebarRow = true {
        didSet { if reachesTitlebarRow != oldValue { updateTitlebarRow() } }
    }
    /// Color laid over unfocused panes, nil when dimming is disabled.
    var unfocusedFill: NSColor?
    private var tree: PaneTree?
    private var renderedVersion = -1
    private var splitViews: [ObjectIdentifier: PaneSplitView] = [:]
    /// Kept while their terminals are in the tree shown, so a header keeps
    /// its state across rebuilds.
    private var cards: [ObjectIdentifier: PaneCardView] = [:]

    func show(_ tree: PaneTree?) {
        if tree === self.tree, tree?.version == renderedVersion { return }
        self.tree = tree
        renderedVersion = tree?.version ?? -1
        splitViews.removeAll()
        subviews.forEach { $0.removeFromSuperview() }
        let surfaces = tree?.surfaces ?? []
        cards = cards.filter { _, card in surfaces.contains { $0 === card.surface } }
        needsDisplay = true
        guard let tree else { return }
        addSubview(tree.zoomed.map(card(for:)) ?? build(tree.root))
        updateTitlebarRow()
        needsLayout = true
    }

    /// The panes whose top edge is the tree's: all of a zoomed tab's one
    /// pane, and otherwise those not below another.
    static func topRow<Leaf>(of tree: PaneTreeModel<Leaf>) -> [Leaf] {
        if let zoomed = tree.zoomed { return [zoomed] }
        return tree.frames().filter { abs($0.frame.maxY - 1) < PaneTreeModel<Leaf>.tolerance }.map(\.leaf)
    }

    private func updateTitlebarRow() {
        let top = reachesTitlebarRow ? tree.map(Self.topRow(of:)) ?? [] : []
        for card in cards.values {
            card.isInTitlebarRow = top.contains { $0 === card.surface }
        }
    }

    override func layout() {
        super.layout()
        subviews.first?.frame = NSRect(
            x: insets.left, y: insets.bottom,
            width: max(0, bounds.width - insets.left - insets.right),
            height: max(0, bounds.height - insets.top - insets.bottom))
    }

    /// The space around the panes is the window's chrome.
    override func mouseDown(with event: NSEvent) {
        guard let window else { return super.mouseDown(with: event) }
        window.titlebarMouseDown(event)
    }

    func updateFocus(_ focused: TerminalSurfaceView?) {
        let surfaces = tree?.surfaces ?? []
        let isSplit = surfaces.count > 1
        let dims = isSplit && tree?.zoomed == nil
        for surface in surfaces {
            let dimColor = dims && surface !== focused ? unfocusedFill : nil
            surface.setDimColor(dimColor)
            cards[ObjectIdentifier(surface)]?.dimColor = dimColor
        }
        for card in cards.values {
            card.isFocusedPane = card.surface === focused
            card.isZoomed = tree?.zoomed === card.surface
            card.canZoom = isSplit
        }
    }

    func updateTitles() {
        for card in cards.values {
            card.title = card.surface.displayTitle
        }
    }

    private func card(for surface: TerminalSurfaceView) -> PaneCardView {
        if let card = cards[ObjectIdentifier(surface)] {
            card.removeFromSuperview()
            return card
        }
        let card = PaneCardView(surface: surface)
        card.colors = colors
        card.titlebarInset = titlebarInset
        card.title = surface.displayTitle
        card.onAction = { [weak self, unowned card] action in
            self?.perform(action, on: card.surface)
        }
        cards[ObjectIdentifier(surface)] = card
        return card
    }

    private func perform(_ action: PaneCardView.Action, on surface: TerminalSurfaceView) {
        switch action {
        case .focus: window?.makeFirstResponder(surface)
        case .splitRight: delegate?.paneTree(self, split: surface, direction: .right)
        case .splitDown: delegate?.paneTree(self, split: surface, direction: .down)
        case .toggleZoom: delegate?.paneTree(self, toggleZoomOf: surface)
        case .close: delegate?.paneTree(self, close: surface)
        }
    }

    private func build(_ pane: Pane) -> NSView {
        switch pane.content {
        case .leaf(let surface):
            return card(for: surface)
        case .split(_, let first, let second):
            let split = PaneSplitView(pane: pane)
            splitViews[ObjectIdentifier(pane)] = split
            split.addArrangedSubview(build(first))
            split.addArrangedSubview(build(second))
            return split
        }
    }

    /// Where the divider may go: each pane keeps 80 points while there is
    /// room for both, and an even share of what there is when there is not.
    static func dividerRange(available: CGFloat) -> ClosedRange<CGFloat> {
        let available = max(0, available)
        let minimum = min(80, (available / 2).rounded(.down))
        // Within the ratios a pane may hold, so the tree keeps what is shown.
        let ratios = Pane.ratios
        let lower = max(minimum, (ratios.lowerBound * available).rounded(.up))
        let upper = min(available - minimum, (ratios.upperBound * available).rounded(.down))
        return lower <= upper ? lower...upper : minimum...(available - minimum)
    }

    /// How a split of the given length is shared by its two panes once the
    /// gap is taken out, in whole points so every card edge and hairline lands
    /// on a device pixel. The first pane takes the rounding.
    static func splitSizes(length: CGFloat, ratio: CGFloat) -> (first: CGFloat, second: CGFloat) {
        let available = max(0, length.rounded(.down) - gap)
        let first = min(available, max(0, (ratio * available).rounded()))
        return (first, available - first)
    }

    /// Moves the divider that borders the pane in the given direction.
    func resize(_ surface: TerminalSurfaceView, direction: ResizeDirection, amount: CGFloat) {
        guard let tree, var child = tree.node(for: surface) else { return }
        let horizontal = direction == .left || direction == .right
        let towardSecond = direction == .right || direction == .down
        while let parent = child.parent {
            if (parent.axis == .horizontal) == horizontal, (child === parent.children?.first) == towardSecond,
                let split = splitViews[ObjectIdentifier(parent)]
            {
                split.setPosition((split.dividerPosition + (towardSecond ? amount : -amount)).rounded(), ofDividerAt: 0)
                return
            }
            child = parent
        }
    }
}

/// The divider is the gap between two cards, left for the backdrop to show.
/// The panes are laid out from the tree's ratio rather than resized in
/// proportion, which would leave them on fractions of a point.
private final class PaneSplitView: NSSplitView {
    private let pane: Pane
    /// Set while the panes are laid out from the ratio, which then stays as
    /// it was rather than taking on the rounding.
    private var isApplyingRatio = false
    /// A split view that is its own delegate sends AppKit into endless
    /// recursion when it checks the responder chain for toggleSidebar.
    private lazy var events = Events(owner: self)

    init(pane: Pane) {
        self.pane = pane
        super.init(frame: .zero)
        isVertical = pane.axis == .horizontal
        delegate = events
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var dividerThickness: CGFloat { PaneTreeView.gap }

    override func drawDivider(in rect: NSRect) {}

    private var length: CGFloat {
        isVertical ? bounds.width : bounds.height
    }

    /// What the two panes share, without the divider.
    private var available: CGFloat {
        PaneTreeView.splitSizes(length: length, ratio: 0).second
    }

    var dividerPosition: CGFloat {
        guard let first = arrangedSubviews.first else { return 0 }
        return isVertical ? first.frame.width : first.frame.height
    }

    private func applyRatio() {
        guard arrangedSubviews.count == 2 else { return }
        let sizes = PaneTreeView.splitSizes(length: length, ratio: pane.ratio)
        isApplyingRatio = true
        defer { isApplyingRatio = false }
        let (first, second) = (arrangedSubviews[0], arrangedSubviews[1])
        if isVertical {
            first.frame = NSRect(x: 0, y: 0, width: sizes.first, height: bounds.height)
            second.frame = NSRect(x: sizes.first + dividerThickness, y: 0, width: sizes.second, height: bounds.height)
        } else {
            first.frame = NSRect(x: 0, y: 0, width: bounds.width, height: sizes.first)
            second.frame = NSRect(x: 0, y: sizes.first + dividerThickness, width: bounds.width, height: sizes.second)
        }
    }

    private final class Events: NSObject, NSSplitViewDelegate {
        unowned let owner: PaneSplitView

        init(owner: PaneSplitView) {
            self.owner = owner
        }

        func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
            owner.applyRatio()
        }

        func splitViewDidResizeSubviews(_ notification: Notification) {
            // AppKit also reports the panes it laid out from the ratio, which
            // would store the ratio with the rounding taken on.
            guard !owner.isApplyingRatio, owner.available > 0,
                owner.dividerPosition != PaneTreeView.splitSizes(length: owner.length, ratio: owner.pane.ratio).first
            else { return }
            owner.pane.setRatio(owner.dividerPosition / owner.available)
        }

        func splitView(_ splitView: NSSplitView, constrainSplitPosition proposedPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
            proposedPosition.rounded()
        }

        func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
            PaneTreeView.dividerRange(available: owner.available).lowerBound
        }

        func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
            PaneTreeView.dividerRange(available: owner.available).upperBound
        }
    }
}
