import AppKit
import GhosttyKit

/// AppKit input for one embedded Ghostty surface: keys, the input method, the
/// mouse, scrolling, and copy and paste. Ghostty decides what each event means.
/// This view only translates AppKit's events for it.
///
/// A subclass owns the surface's lifetime, focus and layout, and sets `surface`.
class TerminalInputView: NSView {
  static let pasteTypes: [NSPasteboard.PasteboardType] = [.string, .fileURL]
  var surface: ghostty_surface_t?

  /// Text the input method is composing. Ghostty draws it as preedit.
  var markedText = NSMutableAttributedString()
  /// Text the input method committed during the current `keyDown`. Nil outside one.
  var committedText: [String]?
  /// When `performKeyEquivalent` last let a Command or Control key through to AppKit.
  var deferredKeyEquivalent: TimeInterval?
  var pendingSurrogate: UInt16?
  private var commandReleaseMonitor: Any?
  var mouseTracking: NSTrackingArea?
  var cursor = NSCursor.iBeam

  override var acceptsFirstResponder: Bool { true }

  var presentingWindow: NSWindow? {
    // AppKit calls viewDidUnhide while removing a child from a hidden parent.
    // The child still has its old window at that point.
    guard let window, !isHidden, superview?.isHiddenOrHasHiddenAncestor == false else { return nil }
    return window
  }

  /// Whether keys go to this terminal.
  var isFocused: Bool {
    guard let window = presentingWindow else { return false }
    return window.isKeyWindow && window.firstResponder === self
  }

  /// Runs a Ghostty keybinding action, such as `copy_to_clipboard`.
  @discardableResult
  func perform(_ action: String) -> Bool {
    guard let surface else { return false }
    return action.withCString {
      ghostty_surface_binding_action(surface, $0, UInt(action.utf8.count))
    }
  }

  @objc func copy(_ sender: Any?) { perform("copy_to_clipboard") }
  @objc func paste(_ sender: Any?) { perform("paste_from_clipboard") }
  override func selectAll(_ sender: Any?) { perform("select_all") }

  // MARK: Keys

  override func keyDown(with event: NSEvent) {
    guard let surface else { return interpretKeyEvents([event]) }
    let translation = translationEvent(for: event, surface: surface)
    let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS

    // The input method runs inside interpretKeyEvents and answers through
    // NSTextInputClient. Text it commits there is collected and sent below.
    committedText = []
    defer { committedText = nil }
    let wasComposing = hasMarkedText()
    let layout = wasComposing ? nil : TerminalInput.keyboardLayout
    deferredKeyEquivalent = nil
    interpretKeyEvents([translation])

    // The key switched the input source, so it isn't for the terminal.
    if !wasComposing && layout != TerminalInput.keyboardLayout { return }
    syncPreedit(clearIfNeeded: wasComposing)

    // A key that just ended composition, such as Backspace cancelling Japanese
    // input, is still part of it and must not also reach the shell.
    let composing = hasMarkedText() || wasComposing
    let committed = committedText ?? []
    if !committed.isEmpty {
      for text in committed where !TerminalInput.isComposingControl(text, composing: composing) {
        if wasComposing {
          sendCommitted(text, action: action)
        } else {
          sendKey(action, event: event, translation: translation, text: text)
        }
      }
      if wasComposing
        && TerminalInput.replaysAfterCommit(
          keyCode: translation.keyCode, flags: translation.modifierFlags)
      {
        sendKey(action, event: event, translation: translation)
      }
      return
    }
    if TerminalInput.isComposingControl(event.characters, composing: composing) { return }
    sendKey(
      action, event: event, translation: translation, text: translation.ghosttyText,
      composing: composing)
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if let commandReleaseMonitor {
      NSEvent.removeMonitor(commandReleaseMonitor)
      self.commandReleaseMonitor = nil
    }
    unregisterDraggedTypes()
    super.viewWillMove(toWindow: newWindow)
    guard newWindow != nil else { return }
    registerForDraggedTypes(Self.pasteTypes)
    // AppKit drops Command-modified key releases before they reach the responder chain.
    // Like Ghostty, intercept only those releases, and only in the focused terminal.
    commandReleaseMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) {
      [weak self] event in
      guard event.modifierFlags.contains(.command), let self, self.isFocused else { return event }
      self.keyUp(with: event)
      return nil
    }
  }

  isolated deinit {
    unregisterDraggedTypes()
    if let commandReleaseMonitor { NSEvent.removeMonitor(commandReleaseMonitor) }
  }

  override func keyUp(with event: NSEvent) {
    sendKey(GHOSTTY_ACTION_RELEASE, event: event)
  }

  override func flagsChanged(with event: NSEvent) {
    guard !hasMarkedText(),
      let action = TerminalInput.modifierAction(keyCode: event.keyCode, flags: event.modifierFlags)
    else { return }
    sendKey(action, event: event)
  }

  /// AppKit offers Command and some Control keys here before `keyDown`. Ghostty's
  /// own bindings run at once. Anything else goes through AppKit first, so menu
  /// shortcuts win, and comes back by `doCommand(by:)` if nothing took it.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard event.type == .keyDown, isFocused, let surface else { return false }
    var key = event.ghosttyKey(GHOSTTY_ACTION_PRESS)
    var flags = ghostty_binding_flags_e(0)
    let bound = (event.characters ?? "").withCString { text in
      key.text = text
      return ghostty_surface_key_is_binding(surface, key, &flags)
    }
    if bound {
      keyDown(with: event)
      return true
    }

    let characters: String
    switch event.charactersIgnoringModifiers {
    case "\r":
      // AppKit would turn Control-Return into a context menu request.
      guard event.modifierFlags.contains(.control) else { return false }
      characters = "\r"
    case "/":
      // AppKit beeps at Control-/. Terminals read it as Control-_.
      guard event.modifierFlags.contains(.control),
        event.modifierFlags.isDisjoint(with: [.shift, .command, .option])
      else { return false }
      characters = "_"
    default:
      // AppKit synthesizes some events, such as Escape for Command-period, with no timestamp.
      if event.timestamp == 0 { return false }
      guard !event.modifierFlags.isDisjoint(with: [.command, .control]) else {
        deferredKeyEquivalent = nil
        return false
      }
      // The second time the same event arrives, AppKit didn't want it.
      guard deferredKeyEquivalent == event.timestamp else {
        deferredKeyEquivalent = event.timestamp
        return false
      }
      deferredKeyEquivalent = nil
      characters = event.characters ?? ""
    }

    guard
      let replacement = NSEvent.keyEvent(
        with: .keyDown, location: event.locationInWindow, modifierFlags: event.modifierFlags,
        timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
        characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: event.isARepeat, keyCode: event.keyCode)
    else { return false }
    keyDown(with: replacement)
    return true
  }

  /// The event to translate into text. Ghostty may want other modifiers than
  /// the ones held, as when Option acts as Alt.
  private func translationEvent(for event: NSEvent, surface: ghostty_surface_t) -> NSEvent {
    let wanted = NSEvent.ModifierFlags(
      ghosttyMods: ghostty_surface_key_translation_mods(surface, event.modifierFlags.ghosttyMods))
    // Only these four change. The other bits matter to some dead keys.
    var flags = event.modifierFlags
    for flag in [NSEvent.ModifierFlags.shift, .control, .option, .command] {
      if wanted.contains(flag) { flags.insert(flag) } else { flags.remove(flag) }
    }
    // The same event object must go back to AppKit when nothing changed, or
    // Korean input breaks.
    guard flags != event.modifierFlags else { return event }
    return NSEvent.keyEvent(
      with: event.type, location: event.locationInWindow, modifierFlags: flags,
      timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
      characters: event.characters(byApplyingModifiers: flags) ?? "",
      charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
      isARepeat: event.isARepeat, keyCode: event.keyCode) ?? event
  }

  @discardableResult
  private func sendKey(
    _ action: ghostty_input_action_e, event: NSEvent, translation: NSEvent? = nil,
    text: String? = nil, composing: Bool = false
  ) -> Bool {
    guard let surface else { return false }
    var key = event.ghosttyKey(action, translationMods: translation?.modifierFlags)
    key.composing = composing
    guard let text = TerminalInput.keyText(text) else { return ghostty_surface_key(surface, key) }
    return text.withCString {
      key.text = $0
      return ghostty_surface_key(surface, key)
    }
  }

  /// Sends text the input method produced as typed input with no key, so
  /// programs never take it for a paste.
  func sendCommitted(_ text: String, action: ghostty_input_action_e = GHOSTTY_ACTION_PRESS) {
    guard let surface, !text.isEmpty else { return }
    var key = ghostty_input_key_s()
    key.action = action
    text.withCString {
      key.text = $0
      _ = ghostty_surface_key(surface, key)
    }
  }
}

extension TerminalInputView: NSMenuItemValidation {
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    switch item.action {
    case #selector(copy(_:)): return surface.map { ghostty_surface_has_selection($0) } ?? false
    case #selector(paste(_:)):
      return NSPasteboard.general.availableType(from: Self.pasteTypes) != nil
    default: return true
    }
  }
}
