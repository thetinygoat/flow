import AppKit
import Carbon
import GhosttyKit

// Conversions from AppKit input to libghostty input. Ghostty encodes keys and
// mouse reports itself. These follow the glue in Ghostty's macOS app (MIT).

extension NSEvent.ModifierFlags {
  /// The flags as libghostty modifiers, including which side is held.
  var ghosttyMods: ghostty_input_mods_e {
    var mods = GHOSTTY_MODS_NONE.rawValue
    if contains(.shift) { mods |= GHOSTTY_MODS_SHIFT.rawValue }
    if contains(.control) { mods |= GHOSTTY_MODS_CTRL.rawValue }
    if contains(.option) { mods |= GHOSTTY_MODS_ALT.rawValue }
    if contains(.command) { mods |= GHOSTTY_MODS_SUPER.rawValue }
    if contains(.capsLock) { mods |= GHOSTTY_MODS_CAPS.rawValue }
    if rawValue & UInt(NX_DEVICERSHIFTKEYMASK) != 0 { mods |= GHOSTTY_MODS_SHIFT_RIGHT.rawValue }
    if rawValue & UInt(NX_DEVICERCTLKEYMASK) != 0 { mods |= GHOSTTY_MODS_CTRL_RIGHT.rawValue }
    if rawValue & UInt(NX_DEVICERALTKEYMASK) != 0 { mods |= GHOSTTY_MODS_ALT_RIGHT.rawValue }
    if rawValue & UInt(NX_DEVICERCMDKEYMASK) != 0 { mods |= GHOSTTY_MODS_SUPER_RIGHT.rawValue }
    return ghostty_input_mods_e(mods)
  }

  /// Shift, Control, Option and Command from libghostty modifiers.
  init(ghosttyMods mods: ghostty_input_mods_e) {
    self.init()
    if mods.rawValue & GHOSTTY_MODS_SHIFT.rawValue != 0 { insert(.shift) }
    if mods.rawValue & GHOSTTY_MODS_CTRL.rawValue != 0 { insert(.control) }
    if mods.rawValue & GHOSTTY_MODS_ALT.rawValue != 0 { insert(.option) }
    if mods.rawValue & GHOSTTY_MODS_SUPER.rawValue != 0 { insert(.command) }
  }
}

extension NSEvent {
  /// A libghostty key event for this key event, without text. The text is a C
  /// string the caller must keep alive across the call into libghostty.
  ///
  /// `translationMods` are the modifiers the characters were produced with,
  /// when Ghostty asked for different ones (Option as Alt).
  func ghosttyKey(
    _ action: ghostty_input_action_e, translationMods: NSEvent.ModifierFlags? = nil
  ) -> ghostty_input_key_s {
    var key = ghostty_input_key_s()
    key.action = action
    key.keycode = UInt32(keyCode)
    key.mods = modifierFlags.ghosttyMods
    // AppKit doesn't say which modifiers produced the text. Control and Command
    // never do, so every other modifier counts as consumed.
    key.consumed_mods =
      (translationMods ?? modifierFlags).subtracting([.control, .command]).ghosttyMods
    // charactersIgnoringModifiers changes with Control held, so apply no modifiers instead.
    if type == .keyDown || type == .keyUp,
      let scalar = characters(byApplyingModifiers: [])?.unicodeScalars.first
    {
      key.unshifted_codepoint = scalar.value
    }
    return key
  }

  /// The text this key produced, as libghostty wants it.
  var ghosttyText: String? {
    guard let characters else { return nil }
    if characters.count == 1, let scalar = characters.unicodeScalars.first {
      // Ghostty encodes Control itself, from the character the key makes without it.
      if scalar.value < 0x20 {
        return self.characters(byApplyingModifiers: modifierFlags.subtracting(.control))
      }
      // AppKit reports function keys as private-use characters.
      if (0xF700...0xF8FF).contains(scalar.value) { return nil }
    }
    return characters
  }
}

enum TerminalInput {
  /// Text for a key event. Nil for empty text and control characters, which
  /// Ghostty encodes from the key itself.
  static func keyText(_ text: String?) -> String? {
    guard let text, let first = text.unicodeScalars.first else { return nil }
    return first.value < 0x20 || first.value == 0x7F ? nil : text
  }

  /// Whether `text` is a lone control character typed while the input method
  /// is composing. It belongs to the input method, not the terminal.
  static func isComposingControl(_ text: String?, composing: Bool) -> Bool {
    guard composing, let scalars = text?.unicodeScalars, scalars.count == 1 else { return false }
    return scalars.first!.value < 0x20
  }

  /// Whether a key that made the input method commit its text should still be
  /// sent. A plain Left Arrow is not: Korean input methods already leave the
  /// caret where it was.
  static func replaysAfterCommit(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
    switch Int(keyCode) {
    case kVK_RightArrow, kVK_DownArrow, kVK_UpArrow: return true
    case kVK_LeftArrow: return !flags.isDisjoint(with: [.shift, .control, .option, .command])
    default: return false
    }
  }

  /// Press or release for a modifier key, or nil for any other key. A right-hand
  /// key is judged by its own side, so letting go of it is a release even while
  /// the left one keeps the modifier set.
  static func modifierAction(
    keyCode: UInt16, flags: NSEvent.ModifierFlags
  ) -> ghostty_input_action_e? {
    let held: Bool
    switch Int(keyCode) {
    case kVK_CapsLock: held = flags.contains(.capsLock)
    case kVK_Shift: held = flags.contains(.shift)
    case kVK_Control: held = flags.contains(.control)
    case kVK_Option: held = flags.contains(.option)
    case kVK_Command: held = flags.contains(.command)
    case kVK_RightShift: held = flags.rawValue & UInt(NX_DEVICERSHIFTKEYMASK) != 0
    case kVK_RightControl: held = flags.rawValue & UInt(NX_DEVICERCTLKEYMASK) != 0
    case kVK_RightOption: held = flags.rawValue & UInt(NX_DEVICERALTKEYMASK) != 0
    case kVK_RightCommand: held = flags.rawValue & UInt(NX_DEVICERCMDKEYMASK) != 0
    default: return nil
    }
    return held ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE
  }

  /// Some input methods deliver a character outside the Basic Multilingual
  /// Plane as two calls, one UTF-16 surrogate each. Holds the first half in
  /// `pending` and returns the whole character with the second.
  static func joinSurrogates(_ string: NSString, pending: inout UInt16?) -> String {
    guard string.length == 1 else {
      pending = nil
      return string as String
    }
    let unit = string.character(at: 0)
    if UTF16.isLeadSurrogate(unit) {
      pending = unit
      return ""
    }
    defer { pending = nil }
    guard UTF16.isTrailSurrogate(unit) else { return string as String }
    return pending.map { String(utf16CodeUnits: [$0, unit], count: 2) } ?? ""
  }

  static func mouseButton(_ number: Int) -> ghostty_input_mouse_button_e {
    // AppKit numbers the back and forward buttons 3 and 4. Ghostty calls them 8 and 9.
    let buttons = [
      GHOSTTY_MOUSE_LEFT, GHOSTTY_MOUSE_RIGHT, GHOSTTY_MOUSE_MIDDLE, GHOSTTY_MOUSE_EIGHT,
      GHOSTTY_MOUSE_NINE, GHOSTTY_MOUSE_SIX, GHOSTTY_MOUSE_SEVEN, GHOSTTY_MOUSE_FOUR,
      GHOSTTY_MOUSE_FIVE, GHOSTTY_MOUSE_TEN, GHOSTTY_MOUSE_ELEVEN,
    ]
    return buttons.indices.contains(number) ? buttons[number] : GHOSTTY_MOUSE_UNKNOWN
  }

  /// Bit 0 says the deltas are precise. Bits 1 to 3 hold the momentum phase.
  static func scrollMods(precise: Bool, momentum: NSEvent.Phase) -> ghostty_input_scroll_mods_t {
    let phase: ghostty_input_mouse_momentum_e
    switch momentum {
    case .began: phase = GHOSTTY_MOUSE_MOMENTUM_BEGAN
    case .stationary: phase = GHOSTTY_MOUSE_MOMENTUM_STATIONARY
    case .changed: phase = GHOSTTY_MOUSE_MOMENTUM_CHANGED
    case .ended: phase = GHOSTTY_MOUSE_MOMENTUM_ENDED
    case .cancelled: phase = GHOSTTY_MOUSE_MOMENTUM_CANCELLED
    case .mayBegin: phase = GHOSTTY_MOUSE_MOMENTUM_MAY_BEGIN
    default: phase = GHOSTTY_MOUSE_MOMENTUM_NONE
    }
    return (precise ? 1 : 0) | Int32(phase.rawValue) << 1
  }

  /// The current keyboard input source, to notice a key that switched it.
  static var keyboardLayout: String? {
    guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
      let id = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)
    else { return nil }
    return Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String
  }
}
