import AppKit
import GhosttyKit

// Ghostty does selection, mouse reporting and link handling itself. It needs
// the position, buttons, scrolling and pressure, with y counted from the top.
extension TerminalInputView {
  // MARK: Pointer

  /// For Ghostty's `mouse_shape` action.
  func setMouseShape(_ shape: ghostty_action_mouse_shape_e) {
    switch shape {
    case GHOSTTY_MOUSE_SHAPE_DEFAULT: cursor = .arrow
    case GHOSTTY_MOUSE_SHAPE_TEXT: cursor = .iBeam
    case GHOSTTY_MOUSE_SHAPE_VERTICAL_TEXT: cursor = .iBeamCursorForVerticalLayout
    case GHOSTTY_MOUSE_SHAPE_POINTER: cursor = .pointingHand
    case GHOSTTY_MOUSE_SHAPE_GRAB: cursor = .openHand
    case GHOSTTY_MOUSE_SHAPE_GRABBING: cursor = .closedHand
    case GHOSTTY_MOUSE_SHAPE_CROSSHAIR: cursor = .crosshair
    case GHOSTTY_MOUSE_SHAPE_CONTEXT_MENU: cursor = .contextualMenu
    case GHOSTTY_MOUSE_SHAPE_COPY: cursor = .dragCopy
    case GHOSTTY_MOUSE_SHAPE_ALIAS: cursor = .dragLink
    case GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED, GHOSTTY_MOUSE_SHAPE_NO_DROP:
      cursor = .operationNotAllowed
    case GHOSTTY_MOUSE_SHAPE_COL_RESIZE, GHOSTTY_MOUSE_SHAPE_EW_RESIZE,
      GHOSTTY_MOUSE_SHAPE_E_RESIZE, GHOSTTY_MOUSE_SHAPE_W_RESIZE:
      cursor = .resizeLeftRight
    case GHOSTTY_MOUSE_SHAPE_ROW_RESIZE, GHOSTTY_MOUSE_SHAPE_NS_RESIZE,
      GHOSTTY_MOUSE_SHAPE_N_RESIZE, GHOSTTY_MOUSE_SHAPE_S_RESIZE:
      cursor = .resizeUpDown
    default: return
    }
    window?.invalidateCursorRects(for: self)
  }

  /// For Ghostty's `mouse_visibility` action, which hides the pointer while typing.
  func setMouseVisibility(_ visibility: ghostty_action_mouse_visibility_e) {
    NSCursor.setHiddenUntilMouseMoves(visibility == GHOSTTY_MOUSE_HIDDEN)
  }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: cursor)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    guard mouseTracking == nil else { return }
    // Always active, so a program tracking the mouse still hears it in a background window.
    let area = NSTrackingArea(
      rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeAlways],
      owner: self)
    mouseTracking = area
    addTrackingArea(area)
  }

  private func sendPosition(_ event: NSEvent) {
    guard let surface else { return }
    let point = convert(event.locationInWindow, from: nil)
    ghostty_surface_mouse_pos(
      surface, point.x, bounds.height - point.y, event.modifierFlags.ghosttyMods)
  }

  override func mouseEntered(with event: NSEvent) { sendPosition(event) }
  override func mouseMoved(with event: NSEvent) { sendPosition(event) }
  override func mouseDragged(with event: NSEvent) { sendPosition(event) }
  override func rightMouseDragged(with event: NSEvent) { sendPosition(event) }
  override func otherMouseDragged(with event: NSEvent) { sendPosition(event) }

  override func mouseExited(with event: NSEvent) {
    // A drag keeps reporting positions past the edge.
    guard let surface, NSEvent.pressedMouseButtons == 0 else { return }
    ghostty_surface_mouse_pos(surface, -1, -1, event.modifierFlags.ghosttyMods)
  }

  // MARK: Buttons

  @discardableResult
  private func sendButton(
    _ state: ghostty_input_mouse_state_e, _ button: ghostty_input_mouse_button_e, _ event: NSEvent
  ) -> Bool {
    guard let surface else { return false }
    return ghostty_surface_mouse_button(surface, state, button, event.modifierFlags.ghosttyMods)
  }

  override func mouseDown(with event: NSEvent) {
    if window?.firstResponder !== self { window?.makeFirstResponder(self) }
    // AppKit may skip mouseMoved before a click. Ghostty uses its cached position
    // for button events and ignores duplicate positions.
    sendPosition(event)
    sendButton(GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, event)
  }

  override func mouseUp(with event: NSEvent) {
    sendPosition(event)
    sendButton(GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, event)
    if let surface { ghostty_surface_mouse_pressure(surface, 0, 0) }
  }

  // Ghostty leaves a right click alone unless a program is tracking the mouse.
  // AppKit then asks for the context menu.
  override func rightMouseDown(with event: NSEvent) {
    if !sendButton(GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, event) {
      super.rightMouseDown(with: event)
    }
  }

  override func rightMouseUp(with event: NSEvent) {
    if !sendButton(GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, event) {
      super.rightMouseUp(with: event)
    }
  }

  override func otherMouseDown(with event: NSEvent) {
    sendButton(GHOSTTY_MOUSE_PRESS, TerminalInput.mouseButton(event.buttonNumber), event)
  }

  override func otherMouseUp(with event: NSEvent) {
    sendButton(GHOSTTY_MOUSE_RELEASE, TerminalInput.mouseButton(event.buttonNumber), event)
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = NSMenu()
    menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
    menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
    menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "")
    return menu
  }

  // MARK: Drag and drop

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    guard surface != nil, sender.draggingPasteboard.availableType(from: Self.pasteTypes) != nil
    else { return [] }
    return .copy
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    guard let surface, let text = sender.draggingPasteboard.getOpinionatedStringContents(),
      !text.isEmpty
    else { return false }

    // The drag pasteboard expires when the drop finishes. As in Ghostty, let AppKit
    // finish the drag before paste protection can present a confirmation sheet.
    Task { @MainActor [weak self] in
      guard self?.surface == surface else { return }
      text.withCString { ghostty_surface_paste_text(surface, $0, UInt(text.utf8.count)) }
    }
    return true
  }

  // MARK: Scrolling and pressure

  override func scrollWheel(with event: NSEvent) {
    guard let surface else { return }
    let precise = event.hasPreciseScrollingDeltas
    // Ghostty's own app doubles trackpad deltas, and its scroll speed is tuned for that.
    let scale: CGFloat = precise ? 2 : 1
    ghostty_surface_mouse_scroll(
      surface, event.scrollingDeltaX * scale, event.scrollingDeltaY * scale,
      TerminalInput.scrollMods(precise: precise, momentum: event.momentumPhase))
  }

  /// A force click selects the word under the pointer.
  override func pressureChange(with event: NSEvent) {
    guard let surface else { return }
    ghostty_surface_mouse_pressure(surface, UInt32(event.stage), Double(event.pressure))
  }
}
