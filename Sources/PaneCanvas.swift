import AppKit
import GhosttyKit

typealias PaneTree = SplitTree<PaneView>

final class PaneCanvas: NSView {
  private let runtime: GhosttyRuntime
  let material: WindowMaterial
  private(set) var tree = PaneTree() {
    didSet {
      // Keep the Metal views attached while the tree changes around them.
      if oldValue.structuralIdentity != tree.structuralIdentity {
        for divider in dividers { divider.removeFromSuperview() }
        dividers.removeAll()
        for pane in tree {
          if pane.superview == nil { addSubview(pane) }
          pane.isHidden = tree.zoomed.map { $0 != .leaf(view: pane) } ?? false
        }
        selectionChanged()
      }
      needsLayout = true
    }
  }
  private var dividers: [PaneDivider] = []
  override var isFlipped: Bool { true }

  init(runtime: GhosttyRuntime) {
    self.runtime = runtime
    material = WindowMaterial(color: runtime.background)
    super.init(frame: .zero)
    addSubview(material)
    setAccessibilityRole(.splitGroup)
    setAccessibilityLabel("Split layout")
    setAccessibilityElement(true)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func open(
    from source: PaneView? = nil, direction: PaneTree.NewDirection = .right,
    command: String? = nil
  ) throws {
    let pane = PaneView(background: runtime.background)
    let previous = tree
    if let source {
      tree = try tree.inserting(view: pane, at: source, direction: direction).equalized()
    } else {
      guard tree.isEmpty else { throw PaneTree.SplitError.viewNotFound }
      tree = PaneTree(view: pane)
    }
    layoutSubtreeIfNeeded()
    do {
      try pane.terminal.start(runtime, command: command, inheriting: source?.terminal.surface)
    } catch {
      pane.removeFromSuperview()
      tree = previous
      if let source { window?.makeFirstResponder(source.terminal) }
      throw error
    }
    window?.makeFirstResponder(pane.terminal)
  }

  func selectionChanged() {
    let selection = (window as? TerminalWindow)?.selectedTerminal
    for pane in tree {
      pane.updateSelection(active: pane.terminal === selection, split: tree.isSplit)
    }
  }

  func stop() {
    for pane in tree { pane.terminal.stop() }
    tree = PaneTree()
  }

  func close(_ terminal: TerminalView) {
    guard let window, let pane = terminal.superview as? PaneView, pane.superview === self,
      let surface = terminal.surface
    else { return }
    if let sheet = window.attachedSheet {
      guard ghostty_surface_process_exited(surface) else { return }
      if sheet === terminal.clipboardSheet || !tree.isSplit {
        window.endSheet(sheet, returnCode: .cancel)
      }
    }
    guard tree.isSplit else { return window.performClose(nil) }
    guard Self.confirmClose([terminal]), terminal.surface == surface else { return }
    let target = PaneTree.Node.leaf(view: pane)
    let next = tree.focusTarget(for: .previous, from: target)
    let focused = (window as? TerminalWindow)?.selectedTerminal === terminal
    tree = tree.removing(target).equalized()
    if focused, let next { window.makeFirstResponder(next.terminal) }
    terminal.stop()
    pane.removeFromSuperview()
  }

  static func confirmClose(_ terminals: [TerminalView]) -> Bool {
    guard terminals.contains(where: { $0.surface.map(ghostty_surface_needs_confirm_quit) == true })
    else { return true }
    let alert = NSAlert()
    let multiple = terminals.count > 1
    alert.messageText = multiple ? "Close all panes?" : "Close this terminal?"
    alert.informativeText =
      multiple
      ? "Closing the window will stop the running processes in all panes."
      : "Closing the terminal will stop its running processes."
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: multiple ? "Close All Panes" : "Close Terminal")
    return alert.runModal() == .alertSecondButtonReturn
  }

  func handle(_ action: ghostty_action_s, from terminal: TerminalView) -> Bool {
    guard let pane = terminal.superview as? PaneView, pane.superview === self, !pane.isHidden
    else { return false }
    let node = PaneTree.Node.leaf(view: pane)
    switch action.tag {
    case GHOSTTY_ACTION_NEW_SPLIT:
      let direction: PaneTree.NewDirection
      switch action.action.new_split {
      case GHOSTTY_SPLIT_DIRECTION_RIGHT: direction = .right
      case GHOSTTY_SPLIT_DIRECTION_DOWN: direction = .down
      case GHOSTTY_SPLIT_DIRECTION_LEFT: direction = .left
      case GHOSTTY_SPLIT_DIRECTION_UP: direction = .up
      default: return false
      }
      // Resizing a surface or changing focus inside a Ghostty callback can reenter it.
      Task { @MainActor [weak self, weak pane] in
        guard let self, let pane, pane.superview === self, pane.terminal.surface != nil else {
          return
        }
        do { try self.open(from: pane, direction: direction) } catch {
          self.window?.presentError(error)
        }
      }
      return true
    case GHOSTTY_ACTION_GOTO_SPLIT:
      let direction: PaneTree.FocusDirection
      switch action.action.goto_split {
      case GHOSTTY_GOTO_SPLIT_PREVIOUS: direction = .previous
      case GHOSTTY_GOTO_SPLIT_NEXT: direction = .next
      case GHOSTTY_GOTO_SPLIT_LEFT: direction = .spatial(.left)
      case GHOSTTY_GOTO_SPLIT_RIGHT: direction = .spatial(.right)
      case GHOSTTY_GOTO_SPLIT_UP: direction = .spatial(.up)
      case GHOSTTY_GOTO_SPLIT_DOWN: direction = .spatial(.down)
      default: return false
      }
      guard let next = tree.focusTarget(for: direction, from: node), next !== pane else {
        return false
      }
      Task { @MainActor [weak self, weak next] in
        guard let self, let next, next.superview === self else { return }
        if self.tree.isZoomed {
          self.tree = PaneTree(root: self.tree.root, zoomed: .leaf(view: next))
        }
        self.window?.makeFirstResponder(next.terminal)
      }
      return true
    case GHOSTTY_ACTION_RESIZE_SPLIT:
      let resize = action.action.resize_split
      let direction: PaneTree.Spatial.Direction
      switch resize.direction {
      case GHOSTTY_RESIZE_SPLIT_LEFT: direction = .left
      case GHOSTTY_RESIZE_SPLIT_RIGHT: direction = .right
      case GHOSTTY_RESIZE_SPLIT_UP: direction = .up
      case GHOSTTY_RESIZE_SPLIT_DOWN: direction = .down
      default: return false
      }
      guard !tree.isZoomed,
        let updated = try? tree.resizing(
          node: node, by: resize.amount,
          in: direction, with: bounds)
      else { return false }
      tree = updated
      return true
    case GHOSTTY_ACTION_TOGGLE_SPLIT_ZOOM:
      guard tree.isSplit else { return false }
      Task { @MainActor [weak self, weak pane] in
        guard let self, let pane, pane.superview === self else { return }
        self.tree = PaneTree(
          root: self.tree.root, zoomed: self.tree.isZoomed ? nil : .leaf(view: pane))
        self.window?.makeFirstResponder(pane.terminal)
      }
      return true
    case GHOSTTY_ACTION_EQUALIZE_SPLITS:
      guard tree.isSplit else { return false }
      tree = tree.equalized()
      return true
    default: return false
    }
  }

  override func layout() {
    super.layout()
    material.frame = bounds
    guard let root = tree.zoomed ?? tree.root else { return }
    var index = 0
    layout(root, in: bounds, dividerIndex: &index)
  }

  private func layout(_ node: PaneTree.Node, in rect: CGRect, dividerIndex: inout Int) {
    switch node {
    case .leaf(let pane):
      pane.frame = rect
      pane.position =
        rect.minY != bounds.minY ? .interior : (rect.minX == bounds.minX ? .leading : .top)
    case .split(let split):
      let columns = split.direction == .horizontal
      let length = columns ? rect.width : rect.height
      let minimum = min(length / 2, columns ? ChromeMetrics.minWidth : ChromeMetrics.minHeight)
      let offset = max(minimum, min(length - minimum, (length * split.ratio).rounded()))
      let (first, second) = rect.divided(atDistance: offset, from: columns ? .minXEdge : .minYEdge)
      if dividers.count == dividerIndex {
        let divider = PaneDivider()
        dividers.append(divider)
        addSubview(divider)
      }
      let divider = dividers[dividerIndex]
      dividerIndex += 1
      // The drag target overlaps both panes. It takes no space from either terminal.
      let hit = ChromeMetrics.dividerHitWidth
      divider.frame =
        columns
        ? CGRect(x: second.minX - hit / 2, y: rect.minY, width: hit, height: rect.height)
        : CGRect(x: rect.minX, y: second.minY - hit / 2, width: rect.width, height: hit)
      divider.configure(node: node, region: rect, columns: columns, minimum: minimum)
      layout(split.left, in: first, dividerIndex: &dividerIndex)
      layout(split.right, in: second, dividerIndex: &dividerIndex)
    }
  }

  func resize(_ node: PaneTree.Node, to ratio: Double) {
    if let updated = try? tree.replacing(node: node, with: node.resizing(to: ratio)) {
      tree = updated
      layoutSubtreeIfNeeded()
    }
  }
}

private final class PaneDivider: NSView {
  private var columns = false
  private var move: ((CGFloat) -> Void)?
  private var offset: CGFloat = 0

  func configure(node: PaneTree.Node, region: CGRect, columns: Bool, minimum: CGFloat) {
    self.columns = columns
    let length = columns ? region.width : region.height
    move = { [weak self] position in
      guard let canvas = self?.superview as? PaneCanvas, length > 0 else { return }
      let distance = position - (columns ? region.minX : region.minY)
      canvas.resize(node, to: max(minimum, min(length - minimum, distance)) / length)
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.splitter)
    setAccessibilityLabel("Resize panes")
  }

  override func draw(_ dirtyRect: NSRect) {
    let pixel = 1 / (window?.backingScaleFactor ?? 1)
    let line =
      columns
      ? CGRect(x: bounds.midX, y: 0, width: pixel, height: bounds.height)
      : CGRect(x: 0, y: bounds.midY, width: bounds.width, height: pixel)
    NSColor.separatorColor.setFill()
    line.fill()
  }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: columns ? .resizeLeftRight : .resizeUpDown)
  }

  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    offset = columns ? point.x - bounds.midX : bounds.midY - point.y
  }

  override func mouseDragged(with event: NSEvent) {
    guard let point = superview?.convert(event.locationInWindow, from: nil) else { return }
    move?((columns ? point.x : point.y) - offset)
  }
}
