import AppKit
import GhosttyKit

// The input method talks to the view through this protocol: dead keys,
// composition for Japanese, Chinese and Korean, dictation, and the emoji picker.
extension TerminalInputView: NSTextInputClient {
  func hasMarkedText() -> Bool { markedText.length > 0 }

  func markedRange() -> NSRange { NSRange(location: 0, length: markedText.length) }

  func selectedRange() -> NSRange {
    guard let surface else { return NSRange() }
    var text = ghostty_text_s()
    guard ghostty_surface_read_selection(surface, &text) else { return NSRange() }
    defer { ghostty_surface_free_text(surface, &text) }
    return NSRange(location: Int(text.offset_start), length: Int(text.offset_len))
  }

  func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    switch string {
    case let value as NSAttributedString: markedText = .init(attributedString: value)
    case let value as String: markedText = .init(string: value)
    default: return
    }
    // keyDown syncs once the input method is done. Outside it, such as an input
    // source switch while composing, nothing else would.
    if committedText == nil { syncPreedit() }
  }

  func unmarkText() {
    guard hasMarkedText() else { return }
    markedText.mutableString.setString("")
    syncPreedit()
  }

  func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

  /// AppKit asks with ranges that match nothing in a terminal, so the answer
  /// is always the selection.
  func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?)
    -> NSAttributedString?
  {
    guard let surface, range.length > 0 else { return nil }
    var text = ghostty_text_s()
    guard ghostty_surface_read_selection(surface, &text) else { return nil }
    defer { ghostty_surface_free_text(surface, &text) }
    return NSAttributedString(string: String(cString: text.text))
  }

  func characterIndex(for point: NSPoint) -> Int { 0 }

  /// Where the input method's candidate window goes: the cursor's cell, on screen.
  func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
    guard let surface, let window else { return .zero }
    let size = ghostty_surface_size(surface)
    let cell = convertFromBacking(
      NSSize(width: Double(size.cell_width_px), height: Double(size.cell_height_px)))
    var x = 0.0
    var y = 0.0
    var width = Double(cell.width)
    var height = Double(cell.height)
    ghostty_surface_ime_point(surface, &x, &y, &width, &height)
    // Dictation places its microphone at a caret, which has no width.
    if range.length == 0, width > 0 {
      width = 0
      x += cell.width * Double(range.location)
    }
    let rect = NSRect(x: x, y: bounds.height - y, width: width, height: max(height, cell.height))
    return window.convertToScreen(convert(rect, to: nil))
  }

  func insertText(_ string: Any, replacementRange: NSRange) {
    guard NSApp.currentEvent != nil else { return }
    let text: String
    switch string {
    case let value as NSAttributedString: text = value.string
    case let value as NSString:
      text = TerminalInput.joinSurrogates(value, pending: &pendingSurrogate)
    default: return
    }
    unmarkText()
    // Inside keyDown the text is sent with its key, after the input method returns.
    if committedText != nil {
      committedText?.append(text)
    } else {
      sendCommitted(text)
    }
  }

  /// AppKit calls this for keys it maps to editing commands, and beeps unless
  /// it is overridden. Ghostty encodes those keys from the key itself.
  override func doCommand(by selector: Selector) {
    // A Command or Control key that nothing in AppKit took comes back here.
    // Sending the event again makes performKeyEquivalent pass it to keyDown.
    if let deferredKeyEquivalent, let event = NSApp.currentEvent,
      deferredKeyEquivalent == event.timestamp
    {
      NSApp.sendEvent(event)
    }
  }

  func syncPreedit(clearIfNeeded: Bool = true) {
    guard let surface else { return }
    if hasMarkedText() {
      let text = markedText.string
      text.withCString { ghostty_surface_preedit(surface, $0, UInt(text.utf8.count)) }
    } else if clearIfNeeded {
      ghostty_surface_preedit(surface, nil, 0)
    }
  }
}
