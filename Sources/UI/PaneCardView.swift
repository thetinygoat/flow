import AppKit

/// One pane: a header with the terminal's title and buttons over the terminal,
/// with rounded corners and a hairline border, set apart from its neighbours
/// by the backdrop around it.
final class PaneCardView: NSView {
    enum Action {
        case focus, splitRight, splitDown, toggleZoom, close
    }

    static let headerHeight: CGFloat = 28
    /// Between a header's edges and what it shows.
    static let headerPadding: CGFloat = 8
    /// Concentric with the window's own corners, a margin further in.
    static let cornerRadius: CGFloat = 16 - WindowChrome.margin
    /// With the terminal's own padding, keeps the text off the rounded
    /// corners and in line with the header's.
    static let terminalInsets = NSEdgeInsets(top: 0, left: 6, bottom: 4, right: 6)

    let surface: TerminalSurfaceView
    var onAction: ((Action) -> Void)?
    private let header = PaneHeaderView()
    private var trackingArea: NSTrackingArea?
    private var isHovered = false {
        didSet { updateHeader() }
    }

    var colors: WindowColors? {
        didSet {
            header.colors = colors
            updateBorder()
            needsDisplay = true
        }
    }

    var isFocusedPane = false {
        didSet {
            guard isFocusedPane != oldValue else { return }
            updateHeader()
            updateBorder()
        }
    }

    /// Laid over the space around the terminal as the terminal lays it over
    /// itself, so an unfocused pane is dimmed as a whole.
    var dimColor: NSColor? {
        didSet { if dimColor != oldValue { needsDisplay = true } }
    }

    var isZoomed = false {
        didSet { header.isZoomed = isZoomed }
    }

    /// A tab without splits has nothing to zoom.
    var canZoom = false {
        didSet { header.canZoom = canZoom }
    }

    var title: String {
        get { header.title }
        set { header.title = newValue }
    }

    /// Where the window's own buttons end, in window coordinates, while they
    /// sit over the panes. A header in the top row starts after them.
    var titlebarInset: CGFloat = 0 {
        didSet { if titlebarInset != oldValue { needsLayout = true } }
    }

    /// Set by the pane tree when this pane's top edge is the window's, under
    /// the window buttons' row.
    var isInTitlebarRow = false {
        didSet { if isInTitlebarRow != oldValue { needsLayout = true } }
    }

    init(surface: TerminalSurfaceView) {
        self.surface = surface
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
        layer?.masksToBounds = true
        header.onAction = { [weak self] action in self?.onAction?(action) }
        header.showsLock = surface.indicatesSecureInput
        surface.onSecureInputIndication = { [weak self] indicates in self?.header.showsLock = indicates }
        addSubview(header)
        addSubview(surface)
        updateHeader()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let headerHeight = min(Self.headerHeight, bounds.height)
        header.frame = NSRect(x: 0, y: bounds.height - headerHeight, width: bounds.width, height: headerHeight)
        header.leadingInset = headerLeadingInset
        let insets = Self.terminalInsets
        surface.frame = NSRect(
            x: insets.left, y: insets.bottom,
            width: max(0, bounds.width - insets.left - insets.right),
            height: max(0, bounds.height - headerHeight - insets.top - insets.bottom))
        needsDisplay = true
    }

    private var headerLeadingInset: CGFloat {
        guard titlebarInset > 0, isInTitlebarRow, window != nil else { return 0 }
        return max(0, titlebarInset - convert(bounds, to: nil).minX)
    }

    /// Fills around the terminal rather than under it, so a translucent
    /// background is not laid over the terminal's own.
    override func draw(_ dirtyRect: NSRect) {
        guard let colors else { return }
        let path = NSBezierPath(rect: bounds)
        path.append(NSBezierPath(rect: surface.frame))
        path.windingRule = .evenOdd
        colors.pane.setFill()
        path.fill()
        if let dimColor {
            dimColor.setFill()
            path.fill()
        }
    }

    private func updateBorder() {
        layer?.borderColor = colors.map { isFocusedPane ? $0.focusedBorder : $0.border }?.cgColor
        layer?.borderWidth = 1 / (window?.backingScaleFactor ?? 2)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateBorder()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    private func updateHeader() {
        header.isFocusedPane = isFocusedPane
        header.showsButtons = isFocusedPane || isHovered
    }
}

/// The strip at the top of a pane. It works as a title bar: a click focuses
/// the pane and a drag moves the window.
private final class PaneHeaderView: NSView {
    var onAction: ((PaneCardView.Action) -> Void)?
    private let icon = NSImageView(image: NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)!)
    private let label = NSTextField(labelWithString: "")
    private let lock = NSImageView(image: NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Secure keyboard entry is on")!)
    private var actions: [(button: NSButton, action: PaneCardView.Action)] = []
    private lazy var zoomButton = button(symbol: "arrow.up.left.and.arrow.down.right", description: "Zoom Split", action: .toggleZoom)
    private lazy var buttons = NSStackView(views: [
        button(symbol: "rectangle.split.2x1", description: "Split Right", action: .splitRight),
        button(symbol: "rectangle.split.1x2", description: "Split Down", action: .splitDown),
        zoomButton,
        button(symbol: "xmark", description: "Close Pane", action: .close),
    ])

    var colors: WindowColors? {
        didSet { updateColors() }
    }

    var isFocusedPane = false {
        didSet { updateColors() }
    }

    var showsButtons = false {
        didSet { buttons.isHidden = !showsButtons }
    }

    var showsLock = false {
        didSet { lock.isHidden = !showsLock }
    }

    var isZoomed = false {
        didSet {
            zoomButton.image = NSImage(
                systemSymbolName: isZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                accessibilityDescription: isZoomed ? "Show All Panes" : "Zoom Split")
            zoomButton.toolTip = isZoomed ? "Show All Panes" : "Zoom Split"
            updateColors()
        }
    }

    var canZoom = false {
        didSet { zoomButton.isHidden = !canZoom }
    }

    var title: String {
        get { label.stringValue }
        set { if newValue != label.stringValue { label.stringValue = newValue } }
    }

    var leadingInset: CGFloat {
        get { iconLeading.constant - PaneCardView.headerPadding }
        set { iconLeading.constant = PaneCardView.headerPadding + newValue }
    }

    private lazy var iconLeading = icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: PaneCardView.headerPadding)

    init() {
        super.init(frame: .zero)
        icon.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        buttons.spacing = 0
        buttons.isHidden = true
        lock.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        lock.toolTip = "Secure keyboard entry is on"
        lock.isHidden = true
        // As wide as a button, so the lock keeps the buttons' spacing beside
        // them and their distance from the edge without them.
        lock.widthAnchor.constraint(equalToConstant: 22).isActive = true
        let trailing = NSStackView(views: [lock, buttons])
        trailing.spacing = 0
        for view in [icon, label, trailing] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            iconLeading,
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            trailing.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 8),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        updateColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func button(symbol: String, description: String, action: PaneCardView.Action) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: description)!, target: self, action: #selector(pressed(_:)))
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        button.toolTip = description
        actions.append((button, action))
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 22),
            button.heightAnchor.constraint(equalToConstant: 22),
        ])
        return button
    }

    @objc private func pressed(_ sender: NSButton) {
        guard let action = actions.first(where: { $0.button === sender })?.action else { return }
        onAction?(action)
    }

    private func updateColors() {
        let text = colors?.text ?? .labelColor
        let secondary = colors?.secondaryText ?? .secondaryLabelColor
        label.textColor = isFocusedPane ? text : secondary
        icon.contentTintColor = secondary
        lock.contentTintColor = secondary
        for case let button as NSButton in buttons.arrangedSubviews {
            button.contentTintColor = secondary
        }
        if isZoomed { zoomButton.contentTintColor = colors?.accent ?? .controlAccentColor }
    }

    override func mouseDown(with event: NSEvent) {
        onAction?(.focus)
        window?.titlebarMouseDown(event)
    }
}
