import AppKit

/// The palette that floats over the window: a search field above the items
/// matching it. Up and down move through the items, Return chooses one and
/// Escape or a click outside cancels. As in VS Code, pressing the palette's
/// shortcut again or an arrow while holding ⌘ steps through the list and
/// letting go of ⌘ chooses the item, so a quick ⌘P P goes back to the previous
/// workspace, ⇧⌘P P to the previous place and ⌘I I to the agent that has
/// waited longest.
final class CommandPaletteView: NSView, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    let mode: CommandPalette.Mode
    /// The terminal in view, which the palette starts on so that stepping once
    /// goes to the previous workspace or place, or the agent that has waited
    /// longest.
    private let current: UUID?
    /// The terminal the palette was opened from. Its menu commands, such as
    /// Find or a font size change, stay enabled while the palette has the
    /// keyboard; the palette is cancelled before they are sent, which puts
    /// the keyboard back with this terminal for them.
    weak var commandTarget: NSResponder?
    /// The item to show behind the palette, or nil for the place the palette
    /// was opened from. Only moving through the list previews: the best match
    /// changes with every letter typed, and the window would jump with it.
    var onPreview: ((CommandPalette.Item?) -> Void)?
    var onChoose: ((CommandPalette.Item) -> Void)?
    var onCancel: (() -> Void)?

    /// As tall as a sidebar row, with the same two lines of text.
    private static let rowHeight: CGFloat = 44
    private static let visibleRows = 9
    /// Lines the search field and the rows' titles up with what a pane's
    /// header shows, measured from a selected row's edge.
    fileprivate static let contentInset = PalettePanel.inset + PaneCardView.headerPadding
    fileprivate static let iconWidth: CGFloat = 22
    fileprivate static let iconSpacing: CGFloat = 10

    private var items: [CommandPalette.Item]
    private let agentIndicator: @MainActor ([UUID]) -> AgentIndicator?
    private var shown: [CommandPalette.Item] = []
    private var selectedTerminal: UUID?
    private var previewedTerminal: UUID?
    private var isUpdating = false
    private var commandReleaseMonitor: Any?
    private var titleBarClickMonitor: Any?

    private let field = PaletteField()
    private let searchIcon = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!)
    private let divider = PaletteDivider()
    private let message = NSTextField(labelWithString: "")
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let panel = PalettePanel()
    private var tableHeight: NSLayoutConstraint!

    var colors: WindowColors? {
        didSet {
            guard let colors else { return }
            panel.colors = colors
            field.textColor = colors.text
            field.placeholderAttributedString = NSAttributedString(string: mode.placeholder, attributes: [
                .foregroundColor: colors.secondaryText,
                .font: field.font as Any,
            ])
            field.caretColor = colors.text
            searchIcon.contentTintColor = colors.secondaryText
            divider.color = colors.border
            message.textColor = colors.secondaryText
            tableView.enumerateAvailableRowViews { rowView, _ in
                (rowView as? PaletteRowView)?.colors = colors
                (rowView.view(atColumn: 0) as? PaletteItemView)?.colors = colors
            }
        }
    }

    init(_ mode: CommandPalette.Mode, items: [CommandPalette.Item], current: UUID?,
         agentIndicator: @escaping @MainActor ([UUID]) -> AgentIndicator?) {
        self.mode = mode
        self.current = current
        self.items = items
        self.agentIndicator = agentIndicator
        super.init(frame: .zero)

        field.placeholderString = mode.placeholder
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15)
        field.delegate = self
        field.cell?.isScrollable = true
        field.cell?.wraps = false

        let column = NSTableColumn(identifier: .init("item"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.intercellSpacing = .zero
        tableView.rowHeight = Self.rowHeight
        tableView.refusesFirstResponder = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(chooseClicked)

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.scrollerStyle = .overlay
        scrollView.automaticallyAdjustsContentInsets = false

        searchIcon.symbolConfiguration = .init(pointSize: 13, weight: .regular)

        message.font = .systemFont(ofSize: 13)

        panel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(panel)
        for view in [searchIcon, field, divider, scrollView, message] {
            view.translatesAutoresizingMaskIntoConstraints = false
            panel.content.addSubview(view)
        }
        tableHeight = scrollView.heightAnchor.constraint(equalToConstant: 0)
        // A short window shrinks the list, which then scrolls, rather than
        // the list growing the window.
        tableHeight.priority = .dragThatCannotResizeWindow
        // Above what any view inside asks for, so only a narrow window makes
        // the panel narrower.
        let preferredWidth = panel.widthAnchor.constraint(equalToConstant: 720)
        preferredWidth.priority = .defaultHigh + 1
        NSLayoutConstraint.activate([
            panel.centerXAnchor.constraint(equalTo: centerXAnchor),
            panel.topAnchor.constraint(equalTo: topAnchor, constant: 72),
            preferredWidth,
            panel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48),
            panel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -24),
            // As wide as a row's icon, so the field lines up with the titles below.
            searchIcon.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: Self.contentInset),
            searchIcon.widthAnchor.constraint(equalToConstant: Self.iconWidth),
            searchIcon.centerYAnchor.constraint(equalTo: field.centerYAnchor),
            field.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: Self.iconSpacing),
            field.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -Self.contentInset),
            // The field takes a row of its own, with the hairline inside its
            // bottom edge so the rows below stay on whole points.
            field.centerYAnchor.constraint(equalTo: panel.topAnchor, constant: Self.rowHeight / 2),
            divider.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: panel.topAnchor, constant: Self.rowHeight),
            // Clipped a gap inside the panel rather than scrolling under its
            // edges, so a selected row is never closer to them than the gap.
            scrollView.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: PalettePanel.inset),
            scrollView.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -PalettePanel.inset),
            tableHeight,
            message.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
        ])
        update()
    }

    deinit {
        commandReleaseMonitor.map(NSEvent.removeMonitor)
        titleBarClickMonitor.map(NSEvent.removeMonitor)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func focusField() {
        window?.makeFirstResponder(field)
    }

    func selectNext() {
        step(by: 1)
    }

    func cancel() {
        onCancel?()
    }

    /// For changes in another window, which the agents palette lists too:
    /// `current` gives each item as it is now, or nil once its terminal has
    /// closed. The list keeps its order, and the selection stays on its item
    /// unless that one closed.
    func updateItems(_ current: (CommandPalette.Item) -> CommandPalette.Item?) {
        let updated = items.compactMap(current)
        guard updated != items else { return }
        items = updated
        update(keeping: selectedTerminal, previews: previewedTerminal != nil)
    }

    /// Agents change state far more often than the list changes, so only the
    /// dots are updated.
    func updateAgentIndicators() {
        for row in shown.indices {
            guard let view = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? PaletteItemView else { continue }
            showAgent(in: view, row: row)
        }
    }

    /// Wraps around at either end. With nothing selected, stepping down starts
    /// at the top and stepping up at the bottom. Stepping with ⌘ held chooses
    /// the item once ⌘ is let go.
    private func step(by offset: Int) {
        guard !shown.isEmpty else { return }
        let from = tableView.selectedRow == -1 ? (offset > 0 ? -1 : 0) : tableView.selectedRow
        select(((from + offset) % shown.count + shown.count) % shown.count)
        guard NSEvent.modifierFlags.contains(.command), commandReleaseMonitor == nil else { return }
        commandReleaseMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            if let self, !event.modifierFlags.contains(.command) {
                choose(tableView.selectedRow)
            }
            return event
        }
    }

    /// The palette covers the window's content but not its title bar, whose
    /// buttons act on the tab in view, so a click there cancels first and the
    /// button then acts on where the palette was opened.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, titleBarClickMonitor == nil else { return }
        titleBarClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            if let self, event.window === window, !bounds.contains(convert(event.locationInWindow, from: nil)) {
                cancel()
            }
            return event
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow == nil else { return }
        for monitor in [commandReleaseMonitor, titleBarClickMonitor].compactMap({ $0 }) {
            NSEvent.removeMonitor(monitor)
        }
        commandReleaseMonitor = nil
        titleBarClickMonitor = nil
    }

    override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        if let commandTarget, commandTarget.responds(to: action) { return commandTarget }
        return super.supplementalTarget(forAction: action, sender: sender)
    }

    /// A click anywhere but the panel cancels, with any button.
    override func mouseDown(with event: NSEvent) {
        cancel()
    }

    override func rightMouseDown(with event: NSEvent) {
        cancel()
    }

    override func otherMouseDown(with event: NSEvent) {
        cancel()
    }

    /// The terminal to keep stays selected while it is shown. Otherwise a
    /// search selects its best match, and no search the terminal in view.
    private func update(keeping terminal: UUID? = nil, previews: Bool = true) {
        isUpdating = true
        shown = CommandPalette.filter(items, query: field.stringValue)
        tableView.reloadData()
        message.isHidden = !shown.isEmpty
        message.stringValue = items.isEmpty ? mode.emptyMessage : "No matches"
        tableHeight.constant = Self.rowHeight * CGFloat(min(max(shown.count, 1), Self.visibleRows))
        let isSearching = !field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
        if let row = row(of: terminal) ?? (isSearching ? shown.indices.first : row(of: current)) {
            select(row)
        } else {
            tableView.deselectAll(nil)
        }
        isUpdating = false
        reportSelection(previews: previews)
    }

    private func reportSelection(previews: Bool = true) {
        let item = shown.indices.contains(tableView.selectedRow) ? shown[tableView.selectedRow] : nil
        selectedTerminal = item?.terminal
        let preview = previews ? item : nil
        guard preview?.terminal != previewedTerminal else { return }
        previewedTerminal = preview?.terminal
        onPreview?(preview)
    }

    private func row(of terminal: UUID?) -> Int? {
        shown.firstIndex { $0.terminal == terminal }
    }

    private func select(_ row: Int) {
        guard shown.indices.contains(row) else { return }
        tableView.selectRowIndexes([row], byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
    }

    private func choose(_ row: Int) {
        guard shown.indices.contains(row) else { return }
        onChoose?(shown[row])
    }

    @objc private func chooseClicked() {
        choose(tableView.clickedRow)
    }

    private func showAgent(in view: PaletteItemView, row: Int) {
        let indicator = agentIndicator(shown[row].terminals)
        view.agentIndicator = indicator
        view.alphaValue = mode.dimsWorkingAgents && indicator == .working ? 0.5 : 1
    }

    // MARK: NSTextFieldDelegate

    func controlTextDidChange(_ notification: Notification) {
        update(previews: false)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        // With ⌘ held the arrows arrive as moves to either end of the text.
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveToBeginningOfDocument(_:)): step(by: -1)
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveToEndOfDocument(_:)): step(by: 1)
        // With nothing selected, Return goes to the first item.
        case #selector(NSResponder.insertNewline(_:)): choose(max(tableView.selectedRow, 0))
        case #selector(NSResponder.cancelOperation(_:)): cancel()
        default: return false
        }
        return true
    }

    // MARK: NSTableViewDataSource, NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        shown.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let view = PaletteItemView(item: shown[row])
        view.colors = colors
        showAgent(in: view, row: row)
        return view
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = PaletteRowView()
        rowView.colors = colors
        return rowView
    }

    /// A search reloads the list and selects its best match in steps, which
    /// are reported once it is done.
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdating else { return }
        reportSelection()
    }
}

/// Frosted like the window, and over the panes rather than the desktop: it
/// blurs them past reading and is tinted as the window's backdrop is. The
/// glass has to clip to its rounded corners, which would clip a shadow too,
/// so the shadow is cast by this view around it.
private final class PalettePanel: NSView {
    /// As round as the cards the palette lies over.
    static let cornerRadius = PaneCardView.cornerRadius
    /// Between the panel's edges and a selected row, as between panes.
    static let inset = PaneTreeView.gap
    let content = NSView()
    private let glass = FrostedView(blendingMode: .withinWindow)

    var colors: WindowColors? {
        didSet { updateColors() }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // Soft, as the hairline already sets the panel apart: the shadow
        // only lifts it off panes of the same colour. Set on the view, as
        // AppKit keeps its layer's shadow in step with the view's.
        let shadow = NSShadow()
        shadow.shadowColor = .shadowColor.withAlphaComponent(0.25)
        shadow.shadowBlurRadius = 16
        shadow.shadowOffset = NSSize(width: 0, height: -4)
        self.shadow = shadow

        content.wantsLayer = true
        content.layer?.cornerRadius = Self.cornerRadius
        content.layer?.masksToBounds = true
        content.translatesAutoresizingMaskIntoConstraints = false
        glass.frame = content.bounds
        glass.autoresizingMask = [.width, .height]
        content.addSubview(glass)
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: Self.cornerRadius, cornerHeight: Self.cornerRadius, transform: nil)
    }

    /// The border is drawn inside the edge, as a pane's is, so it is one
    /// sharp device pixel. It is a focused pane's, as the palette has the
    /// keyboard.
    private func updateColors() {
        guard let colors else { return }
        glass.tintColor = colors.canvas
        content.layer?.borderColor = colors.focusedBorder.cgColor
        content.layer?.borderWidth = 1 / (window?.backingScaleFactor ?? 2)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateColors()
    }

    /// Clicks inside the panel stay in it rather than reaching the backdrop.
    override func mouseDown(with event: NSEvent) {}

    override func rightMouseDown(with event: NSEvent) {}

    override func otherMouseDown(with event: NSEvent) {}
}

/// The search field. It has a field editor of its own, so the caret can take
/// the theme's colour without changing the one the window's other fields
/// share.
private final class PaletteField: NSTextField {
    override class var cellClass: AnyClass? {
        get { PaletteFieldCell.self }
        set {}
    }

    var caretColor: NSColor? {
        get { (cell as? PaletteFieldCell)?.editor.insertionPointColor }
        set { (cell as? PaletteFieldCell)?.editor.insertionPointColor = newValue }
    }
}

private final class PaletteFieldCell: NSTextFieldCell {
    let editor: NSTextView = {
        let editor = NSTextView()
        editor.isFieldEditor = true
        return editor
    }()

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        editor
    }
}

/// A hairline, one device pixel tall on any display.
private final class PaletteDivider: NSView {
    var color: NSColor = .clear {
        didSet { needsDisplay = true }
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = color.cgColor
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 1 / (window?.backingScaleFactor ?? 2))
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        invalidateIntrinsicContentSize()
    }
}

/// Selected the way the sidebar's rows are: raised, with a hairline border,
/// a gap in from the panel's edges and rounded to match its corners.
private final class PaletteRowView: NSTableRowView {
    var colors: WindowColors? {
        didSet { needsDisplay = true }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard let colors else { return }
        let lineWidth = 1 / (window?.backingScaleFactor ?? 2)
        let rect = bounds.insetBy(dx: PalettePanel.inset, dy: 0).insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
        let radius = PalettePanel.cornerRadius - PalettePanel.inset
        let shape = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        colors.raised.setFill()
        shape.fill()
        colors.border.setStroke()
        shape.lineWidth = lineWidth
        shape.stroke()
    }
}

private final class PaletteItemView: NSTableCellView {
    private static let accessorySpacing: CGFloat = 8

    private let icon: PaneLayoutIcon
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let workspace = NSTextField(labelWithString: "")
    private let zoomIcon = NSImageView()
    private let agentIcon = NSImageView()
    private let agentDot = AgentDotView()

    var agentIndicator: AgentIndicator? {
        get { agentDot.indicator }
        set {
            agentDot.indicator = newValue
            agentDot.isHidden = newValue == nil
        }
    }

    var colors: WindowColors? {
        didSet {
            guard let colors else { return }
            title.textColor = colors.text
            for label in [detail, workspace] {
                label.textColor = colors.secondaryText
            }
            for image in [zoomIcon, agentIcon] {
                image.contentTintColor = colors.secondaryText
            }
            icon.color = colors.secondaryText
        }
    }

    init(item: CommandPalette.Item) {
        icon = PaneLayoutIcon(layout: item.layout)
        super.init(frame: .zero)
        title.stringValue = item.title
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        detail.stringValue = item.detail
        detail.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        detail.lineBreakMode = .byTruncatingMiddle
        detail.isHidden = item.detail.isEmpty
        workspace.stringValue = item.workspace
        workspace.font = .systemFont(ofSize: 11)
        workspace.lineBreakMode = .byTruncatingTail
        workspace.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        zoomIcon.isHidden = item.layout.zoom == nil
        if let zoom = item.layout.zoom {
            // The same arrows as zooming a pane and the title bar's Reset zoom.
            let (symbol, label) = switch zoom {
            case .zoomed: ("arrow.up.left.and.arrow.down.right", "Zoomed")
            case .hidden: ("arrow.down.right.and.arrow.up.left", "Hidden by zoom")
            }
            zoomIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            zoomIcon.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
            zoomIcon.toolTip = label
        }

        let text = NSStackView(views: [title, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1

        // The workspace is on every row, so it takes the trailing edge and
        // lines up down the list. What only some rows show goes to its left.
        // An agent Flow has no icon for goes without one.
        agentIcon.image = item.agent.flatMap { NSImage(named: "Agents/\($0)") }
        agentIcon.isHidden = agentIcon.image == nil
        agentIcon.imageScaling = .scaleProportionallyUpOrDown
        agentIcon.toolTip = item.agent

        let accessories = NSStackView(views: [zoomIcon, agentDot, agentIcon])
        accessories.orientation = .horizontal
        accessories.spacing = Self.accessorySpacing
        for view in [icon, text, accessories, workspace] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: CommandPaletteView.contentInset),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: CommandPaletteView.iconWidth),
            icon.heightAnchor.constraint(equalToConstant: 16),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: CommandPaletteView.iconSpacing),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.trailingAnchor.constraint(lessThanOrEqualTo: accessories.leadingAnchor, constant: -16),
            agentIcon.widthAnchor.constraint(equalToConstant: 14),
            agentIcon.heightAnchor.constraint(equalToConstant: 14),
            accessories.trailingAnchor.constraint(equalTo: workspace.leadingAnchor, constant: -Self.accessorySpacing),
            // On the title's line, at the middle of its lowercase letters,
            // which sit below the middle of the label.
            accessories.centerYAnchor.constraint(equalTo: title.firstBaselineAnchor, constant: -title.font!.xHeight / 2),
            workspace.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -CommandPaletteView.contentInset),
            workspace.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

/// A tab's split drawn small, with the item's own pane filled in. A tab
/// that isn't split has no pane to pick out, so it is only outlined.
private final class PaneLayoutIcon: NSView {
    private let layout: CommandPalette.PaneLayout

    var color: NSColor? {
        didSet { needsDisplay = true }
    }

    init(layout: CommandPalette.PaneLayout) {
        self.layout = layout
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let color else { return }
        let area = bounds.insetBy(dx: 1, dy: 1)
        for (index, frame) in layout.frames.enumerated() {
            let rect = CGRect(
                x: area.minX + frame.minX * area.width,
                y: area.minY + frame.minY * area.height,
                width: frame.width * area.width,
                height: frame.height * area.height
            ).insetBy(dx: 1, dy: 1)
            let path = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
            if index == layout.highlighted && layout.frames.count > 1 {
                color.withAlphaComponent(0.5).setFill()
                path.fill()
            }
            color.setStroke()
            path.lineWidth = 1
            path.stroke()
        }
    }
}
