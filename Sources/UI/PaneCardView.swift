import AppKit

/// One pane: a header with the terminal's title and buttons over the terminal,
/// with rounded corners and a hairline border, set apart from its neighbours
/// by the backdrop around it.
final class PaneCardView: NSView {
    enum Action {
        case focus, splitRight, splitDown, toggleZoom, close
    }

    static let headerHeight: CGFloat = 28
    /// Concentric with the window's own corners, a gap further in.
    static let cornerRadius: CGFloat = 16 - PaneTreeView.gap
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

    init(surface: TerminalSurfaceView) {
        self.surface = surface
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
        layer?.masksToBounds = true
        header.onAction = { [weak self] action in self?.onAction?(action) }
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
        let insets = Self.terminalInsets
        surface.frame = NSRect(x: insets.left, y: insets.bottom,
                               width: max(0, bounds.width - insets.left - insets.right),
                               height: max(0, bounds.height - headerHeight - insets.top - insets.bottom))
        needsDisplay = true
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

    var isZoomed = false {
        didSet {
            zoomButton.image = NSImage(systemSymbolName: isZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                                       accessibilityDescription: isZoomed ? "Show All Panes" : "Zoom Split")
            zoomButton.toolTip = isZoomed ? "Show All Panes" : "Zoom Split"
        }
    }

    var canZoom = false {
        didSet { zoomButton.isHidden = !canZoom }
    }

    var title: String {
        get { label.stringValue }
        set { if newValue != label.stringValue { label.stringValue = newValue } }
    }

    init() {
        super.init(frame: .zero)
        icon.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        buttons.spacing = 0
        buttons.isHidden = true
        for view in [icon, label, buttons] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            buttons.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 8),
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            buttons.centerYAnchor.constraint(equalTo: centerYAnchor),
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
        for case let button as NSButton in buttons.arrangedSubviews {
            button.contentTintColor = secondary
        }
    }

    override func mouseDown(with event: NSEvent) {
        onAction?(.focus)
        guard let window else { return }
        if event.clickCount == 2 {
            window.performTitlebarDoubleClick()
        } else {
            window.performDrag(with: event)
        }
    }
}

extension NSWindow {
    /// What a double-click on a title bar does, as chosen in System Settings.
    func performTitlebarDoubleClick() {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": performMiniaturize(nil)
        case "None": break
        default: performZoom(nil)
        }
    }
}
