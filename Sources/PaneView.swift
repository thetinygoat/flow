import AppKit

enum ChromeMetrics {
  static let dividerHitWidth: CGFloat = 8
  static let header: CGFloat = 28
  static let windowHeader: CGFloat = 42
  static let closeButtonCenterX: CGFloat = 25
  static let inset: CGFloat = 10
  static let button: CGFloat = 24
  static let titleSize: CGFloat = 13
  static let symbolSize: CGFloat = 11
  static let promptWidth: CGFloat = 18
  static let minWidth: CGFloat = 120
  static let minHeight: CGFloat = 76
}

final class PaneView: NSView, Identifiable {
  let terminal = TerminalView(frame: .zero)
  private let title = NSTextField(labelWithString: "")
  private let prompt = NSTextField(labelWithString: ">_")
  private var buttons: [NSButton] = []
  private let shade = Shade()
  private var active = false
  private var hovered = false
  private var split = false
  enum Position { case leading, top, interior }
  var position: Position = .interior {
    didSet { if oldValue != position { needsLayout = true } }
  }
  var isLeading: Bool { position == .leading }
  private var headerHeight: CGFloat {
    position == .interior || window?.styleMask.contains(.fullScreen) == true
      ? ChromeMetrics.header : ChromeMetrics.windowHeader
  }

  private final class Shade: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  init(background: NSColor) {
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = true
    layer?.backgroundColor = background.cgColor
    addSubview(terminal)
    shade.wantsLayer = true
    shade.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.25).cgColor
    addSubview(shade)
    title.font = .systemFont(ofSize: ChromeMetrics.titleSize)
    title.lineBreakMode = .byTruncatingMiddle
    title.maximumNumberOfLines = 1
    title.isSelectable = false
    prompt.font = .monospacedSystemFont(ofSize: ChromeMetrics.symbolSize, weight: .medium)
    prompt.setAccessibilityElement(false)
    addSubview(title)
    addSubview(prompt)
    for action in [KeyboardShortcuts.PaneAction.close, .zoom, .down, .right] {
      addButton(action)
    }
    terminal.onTitleChange = { [weak self] in self?.updateTitle() }
    terminal.onEvent = { [weak self] _, event in
      guard let self, case .color(.background, let rgb) = event else { return }
      let color = NSColor(
        srgbRed: CGFloat(rgb.red) / 255, green: CGFloat(rgb.green) / 255,
        blue: CGFloat(rgb.blue) / 255, alpha: 1)
      self.layer?.backgroundColor = color.cgColor
      // Changing the terminal's appearance would report a new system scheme to Ghostty.
      let appearance = WindowMaterial.appearance(for: color)
      self.title.appearance = appearance
      self.prompt.appearance = appearance
      self.buttons.forEach { $0.appearance = appearance }
    }
    updateTitle()
    setAccessibilityRole(.group)
    setAccessibilityElement(true)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func addButton(_ action: KeyboardShortcuts.PaneAction) {
    let image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: action.title)?
      .withSymbolConfiguration(.init(pointSize: ChromeMetrics.symbolSize, weight: .regular))
    let button = NSButton(
      image: image ?? NSImage(), target: self, action: #selector(performPaneAction(_:)))
    button.isBordered = false
    button.imageScaling = .scaleProportionallyDown
    button.contentTintColor = .secondaryLabelColor
    button.identifier = NSUserInterfaceItemIdentifier(action.rawValue)
    button.toolTip = action.title + " (" + action.shortcut.displayKey + ")"
    button.setAccessibilityLabel(action.title)
    button.refusesFirstResponder = true
    buttons.append(button)
    addSubview(button)
  }

  @objc private func performPaneAction(_ sender: NSButton) {
    guard let action = sender.identifier?.rawValue else { return }
    window?.makeFirstResponder(terminal)
    terminal.perform(action)
  }

  private func updateTitle() {
    let value = [terminal.displayTitle, terminal.statuses.subtitle].filter { !$0.isEmpty }.joined(
      separator: "  ·  ")
    title.stringValue = value
    title.toolTip = value
    setAccessibilityLabel(value)
  }

  func updateSelection(active: Bool, split: Bool) {
    self.active = active
    self.split = split
    shade.isHidden = active || !split
    let color = active ? NSColor.labelColor : .secondaryLabelColor
    title.textColor = color
    prompt.textColor = color
    needsLayout = true
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
    if window != nil {
      addTrackingArea(
        NSTrackingArea(
          rect: .zero,
          options: [
            .activeInKeyWindow, .mouseEnteredAndExited,
            .inVisibleRect,
          ], owner: self))
    }
  }
  override func mouseEntered(with event: NSEvent) {
    hovered = true
    needsLayout = true
  }
  override func mouseExited(with event: NSEvent) {
    hovered = false
    needsLayout = true
  }

  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(terminal)
    guard position != .interior,
      convert(event.locationInWindow, from: nil).y >= bounds.maxY - headerHeight
    else { return }
    if event.clickCount == 2 {
      window?.performZoom(nil)
    } else if event.clickCount == 1 {
      window?.performDrag(with: event)
    }
  }

  override func layout() {
    super.layout()
    let inset = ChromeMetrics.inset
    let size = ChromeMetrics.button
    let y = bounds.height - headerHeight / 2
    var start = inset
    if isLeading, let window, !window.styleMask.contains(.fullScreen),
      let zoom = window.standardWindowButton(.zoomButton), !zoom.isHidden
    {
      start = max(start, convert(zoom.bounds, from: zoom).maxX + inset)
    }
    var end = bounds.width - inset
    for button in buttons {
      let zoom = button.identifier?.rawValue == KeyboardShortcuts.PaneAction.zoom.rawValue
      button.isHidden =
        end - start < size * 2 || !(active || hovered) || (zoom && !split)
      if button.isHidden { continue }
      end -= size
      button.frame = CGRect(x: end, y: y - size / 2, width: size, height: size)
    }
    prompt.isHidden = end - start < size
    prompt.sizeToFit()
    prompt.setFrameOrigin(CGPoint(x: start, y: (y - prompt.frame.height / 2).rounded()))
    start += ChromeMetrics.promptWidth
    let height = title.intrinsicContentSize.height
    title.frame = CGRect(
      x: start, y: (y - height / 2).rounded(), width: max(0, end - start), height: height)
    terminal.frame = CGRect(
      x: inset, y: inset, width: max(1, bounds.width - 2 * inset),
      height: max(1, bounds.height - headerHeight - inset))
    shade.frame = bounds
  }
}
