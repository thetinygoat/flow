import AppKit

@MainActor
protocol TabBarViewDelegate: AnyObject {
    func tabBar(_ tabBar: TabBarView, didSelectTabAt index: Int)
    func tabBar(_ tabBar: TabBarView, didCloseTabAt index: Int)
}

/// What a tab shows.
struct TabBarItem: Equatable {
    var title: String
    var indicator: AgentIndicator?
}

/// A row of closable tabs on the window's canvas. Hidden by its owner when
/// there is only one tab.
final class TabBarView: NSView {
    /// As tall as a pane's header, so the tabs line up with the headers in
    /// the window's top row.
    static let height = ChromeMetrics.headerHeight
    weak var delegate: TabBarViewDelegate?
    var colors: WindowColors? {
        didSet { items.forEach { $0.colors = colors } }
    }
    private let stack = NSStackView()
    private var items: [TabItemView] = []
    private lazy var stackLeading = stack.leadingAnchor.constraint(equalTo: leadingAnchor)

    /// Keeps the tabs clear of the window buttons while they sit over the bar.
    var leadingInset: CGFloat {
        get { stackLeading.constant }
        set { stackLeading.constant = newValue }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            stackLeading,
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return super.mouseDown(with: event) }
        window.titlebarMouseDown(event)
    }

    func updateIndicator(_ indicator: AgentIndicator?, at index: Int) {
        guard items.indices.contains(index) else { return }
        items[index].agentIndicator = indicator
    }

    /// Titles change with every shell prompt, so items are kept and updated;
    /// views are only added or removed when the number of tabs changes.
    func reload(_ tabs: [TabBarItem], selectedIndex: Int?) {
        while items.count > tabs.count {
            items.removeLast().removeFromSuperview()
        }
        while items.count < tabs.count {
            let item = TabItemView()
            item.colors = colors
            item.onSelect = { [weak self, weak item] in
                guard let self, let item, let index = self.items.firstIndex(of: item) else { return }
                self.delegate?.tabBar(self, didSelectTabAt: index)
            }
            item.onClose = { [weak self, weak item] in
                guard let self, let item, let index = self.items.firstIndex(of: item) else { return }
                self.delegate?.tabBar(self, didCloseTabAt: index)
            }
            stack.addArrangedSubview(item)
            // Tabs share the row evenly, so a crowded row narrows them all
            // rather than squeezing one to nothing.
            if let first = items.first {
                item.widthAnchor.constraint(equalTo: first.widthAnchor).isActive = true
            }
            items.append(item)
            item.heightAnchor.constraint(equalTo: heightAnchor).isActive = true
        }
        for (index, (item, tab)) in zip(items, tabs).enumerated() {
            item.title = tab.title
            item.agentIndicator = tab.indicator
            item.isSelected = index == selectedIndex
        }
    }
}

private final class TabItemView: NSView {
    private static let preferredWidth: CGFloat = 180
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    private let label = NSTextField(labelWithString: "")
    private let close: NSButton
    private let agentMark = AgentMarkView()
    private let glass = SelectionGlass(cornerRadius: ChromeMetrics.selectionCornerRadius)
    private var trackingArea: NSTrackingArea?
    private var isHovered = false {
        didSet {
            updateClose()
            needsDisplay = true
        }
    }

    var title: String {
        get { label.stringValue }
        set { if newValue != label.stringValue { label.stringValue = newValue } }
    }

    var agentIndicator: AgentIndicator? {
        get { agentMark.indicator }
        set {
            agentMark.indicator = newValue
            agentMark.isHidden = newValue == nil
            label.font = .systemFont(ofSize: 13, weight: newValue?.wantsLook == true ? .semibold : .regular)
        }
    }

    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            glass.show(isSelected, in: self)
            updateStyle()
            needsDisplay = true
        }
    }

    var colors: WindowColors? {
        didSet {
            updateStyle()
            needsDisplay = true
        }
    }

    init() {
        self.close = NSButton(
            image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close tab")!,
            target: nil, action: nil)
        super.init(frame: .zero)

        updateStyle()
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)

        close.target = self
        close.action = #selector(closeTapped)
        close.isBordered = false
        close.imagePosition = .imageOnly
        close.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        close.setContentHuggingPriority(.required, for: .horizontal)

        agentMark.isHidden = true
        let stack = NSStackView(views: [agentMark, label, close])
        stack.orientation = .horizontal
        stack.distribution = .fill
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        // A row of tabs gives way before the window does. Were a tab's width
        // or what it shows required, enough tabs would add up to a window too
        // wide for a small display, which then cannot be resized, zoomed or
        // kept on that display. A crowded tab is cut short at its end instead.
        let preferredWidth = widthAnchor.constraint(equalToConstant: Self.preferredWidth)
        preferredWidth.priority = .dragThatCannotResizeWindow
        let fitsContent = stack.trailingAnchor.constraint(equalTo: trailingAnchor)
        fitsContent.priority = .dragThatCannotResizeWindow
        clipsToBounds = true
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            fitsContent,
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            preferredWidth,
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        glass.frame = bounds
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let colors, isHovered, !isSelected else { return }
        colors.hover.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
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

    private func updateStyle() {
        label.textColor = isSelected ? colors?.text ?? .labelColor : colors?.secondaryText ?? .secondaryLabelColor
        close.contentTintColor = colors?.secondaryText ?? .secondaryLabelColor
        agentMark.colors = colors
        glass.colors = colors
        updateClose()
    }

    /// Hiding the button would drop it from the stack and reflow the title,
    /// so it stays in place and only fades out.
    private func updateClose() {
        let visible = isSelected || isHovered
        close.alphaValue = visible ? 1 : 0
        close.isEnabled = visible
    }

    override func mouseDown(with event: NSEvent) {
        onSelect?()
    }

    @objc private func closeTapped() {
        onClose?()
    }
}
