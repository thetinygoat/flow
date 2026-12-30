import AppKit
import Carbon
import GhosttyKit
import XCTest

final class TerminalInputTests: XCTestCase {
  private func key(
    _ characters: String, code: Int = kVK_ANSI_A, flags: NSEvent.ModifierFlags = []
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1, windowNumber: 0,
        context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: UInt16(code)))
  }

  func testModifiersConvertWithTheirSide() {
    let flags = NSEvent.ModifierFlags(
      rawValue: NSEvent.ModifierFlags([.shift, .option]).rawValue | UInt(NX_DEVICERALTKEYMASK))
    let mods = flags.ghosttyMods.rawValue
    XCTAssertEqual(
      mods,
      GHOSTTY_MODS_SHIFT.rawValue | GHOSTTY_MODS_ALT.rawValue | GHOSTTY_MODS_ALT_RIGHT.rawValue)
    XCTAssertEqual(NSEvent.ModifierFlags(ghosttyMods: flags.ghosttyMods), [.shift, .option])
    XCTAssertEqual(NSEvent.ModifierFlags().ghosttyMods.rawValue, GHOSTTY_MODS_NONE.rawValue)
  }

  func testKeyEventCountsTranslationModifiersAsConsumed() throws {
    let event = try key("a", flags: [.control, .option, .shift])
    let held = event.ghosttyKey(GHOSTTY_ACTION_PRESS)
    XCTAssertEqual(held.action, GHOSTTY_ACTION_PRESS)
    XCTAssertEqual(held.keycode, UInt32(kVK_ANSI_A))
    XCTAssertEqual(held.mods.rawValue, event.modifierFlags.ghosttyMods.rawValue)
    XCTAssertEqual(
      held.consumed_mods.rawValue, GHOSTTY_MODS_SHIFT.rawValue | GHOSTTY_MODS_ALT.rawValue)
    XCTAssertNil(held.text)
    XCTAssertFalse(held.composing)

    // With Option acting as Alt, Ghostty translates without it, so it isn't consumed.
    let alt = event.ghosttyKey(GHOSTTY_ACTION_REPEAT, translationMods: [.control, .shift])
    XCTAssertEqual(alt.action, GHOSTTY_ACTION_REPEAT)
    XCTAssertEqual(alt.mods.rawValue, held.mods.rawValue)
    XCTAssertEqual(alt.consumed_mods.rawValue, GHOSTTY_MODS_SHIFT.rawValue)
  }

  func testKeyTextLeavesControlAndFunctionKeysToGhostty() throws {
    XCTAssertEqual(TerminalInput.keyText("a"), "a")
    XCTAssertEqual(TerminalInput.keyText("한"), "한")
    XCTAssertNil(TerminalInput.keyText(nil))
    XCTAssertNil(TerminalInput.keyText(""))
    XCTAssertNil(TerminalInput.keyText("\r"))
    XCTAssertNil(TerminalInput.keyText("\u{7F}"))

    XCTAssertEqual(try key("é").ghosttyText, "é")
    XCTAssertNil(try key("\u{F700}", code: kVK_UpArrow).ghosttyText)
    let control = try key("\u{03}", code: kVK_ANSI_C, flags: .control).ghosttyText
    XCTAssertNotEqual(control, "\u{03}")
  }

  func testControlCharactersStayWithTheInputMethodWhileComposing() {
    XCTAssertTrue(TerminalInput.isComposingControl("\u{08}", composing: true))
    XCTAssertFalse(TerminalInput.isComposingControl("\u{08}", composing: false))
    XCTAssertFalse(TerminalInput.isComposingControl("a", composing: true))
    XCTAssertFalse(TerminalInput.isComposingControl("\u{08}\u{08}", composing: true))
    XCTAssertFalse(TerminalInput.isComposingControl(nil, composing: true))
  }

  func testArrowKeysReplayAfterTheInputMethodCommits() {
    func replays(_ code: Int, _ flags: NSEvent.ModifierFlags = []) -> Bool {
      TerminalInput.replaysAfterCommit(keyCode: UInt16(code), flags: flags)
    }
    XCTAssertTrue(replays(kVK_RightArrow))
    XCTAssertTrue(replays(kVK_UpArrow))
    XCTAssertTrue(replays(kVK_DownArrow))
    XCTAssertFalse(replays(kVK_LeftArrow))
    XCTAssertTrue(replays(kVK_LeftArrow, .shift))
    XCTAssertFalse(replays(kVK_Return))
  }

  func testModifierKeysPressAndRelease() {
    func action(_ code: Int, _ flags: NSEvent.ModifierFlags) -> ghostty_input_action_e? {
      TerminalInput.modifierAction(keyCode: UInt16(code), flags: flags)
    }
    let right = NSEvent.ModifierFlags(
      rawValue: NSEvent.ModifierFlags.shift.rawValue | UInt(NX_DEVICERSHIFTKEYMASK))
    XCTAssertEqual(action(kVK_Shift, .shift), GHOSTTY_ACTION_PRESS)
    XCTAssertEqual(action(kVK_Shift, []), GHOSTTY_ACTION_RELEASE)
    XCTAssertEqual(action(kVK_RightShift, right), GHOSTTY_ACTION_PRESS)
    // The left Shift is still down, so the modifier stays set.
    XCTAssertEqual(action(kVK_RightShift, .shift), GHOSTTY_ACTION_RELEASE)
    XCTAssertEqual(action(kVK_CapsLock, .capsLock), GHOSTTY_ACTION_PRESS)
    XCTAssertEqual(action(kVK_Command, []), GHOSTTY_ACTION_RELEASE)
    XCTAssertNil(action(kVK_ANSI_A, .shift))
  }

  func testSurrogateHalvesJoin() {
    var pending: UInt16?
    let emoji = "😀" as NSString
    XCTAssertEqual(
      TerminalInput.joinSurrogates(emoji.substring(to: 1) as NSString, pending: &pending), "")
    XCTAssertNotNil(pending)
    XCTAssertEqual(
      TerminalInput.joinSurrogates(emoji.substring(from: 1) as NSString, pending: &pending), "😀")
    XCTAssertNil(pending)

    // A second half with no first is dropped. Whole text passes through.
    XCTAssertEqual(
      TerminalInput.joinSurrogates(emoji.substring(from: 1) as NSString, pending: &pending), "")
    XCTAssertEqual(TerminalInput.joinSurrogates("a", pending: &pending), "a")
    XCTAssertEqual(TerminalInput.joinSurrogates(emoji, pending: &pending), "😀")

    // Other text between the halves abandons the first.
    _ = TerminalInput.joinSurrogates(emoji.substring(to: 1) as NSString, pending: &pending)
    XCTAssertEqual(TerminalInput.joinSurrogates("ab", pending: &pending), "ab")
    XCTAssertNil(pending)
  }

  func testMouseButtonsAndScrollModifiers() {
    XCTAssertEqual(TerminalInput.mouseButton(0), GHOSTTY_MOUSE_LEFT)
    XCTAssertEqual(TerminalInput.mouseButton(1), GHOSTTY_MOUSE_RIGHT)
    XCTAssertEqual(TerminalInput.mouseButton(2), GHOSTTY_MOUSE_MIDDLE)
    XCTAssertEqual(TerminalInput.mouseButton(3), GHOSTTY_MOUSE_EIGHT)
    XCTAssertEqual(TerminalInput.mouseButton(4), GHOSTTY_MOUSE_NINE)
    XCTAssertEqual(TerminalInput.mouseButton(11), GHOSTTY_MOUSE_UNKNOWN)
    XCTAssertEqual(TerminalInput.mouseButton(-1), GHOSTTY_MOUSE_UNKNOWN)

    XCTAssertEqual(TerminalInput.scrollMods(precise: false, momentum: []), 0)
    XCTAssertEqual(TerminalInput.scrollMods(precise: true, momentum: []), 1)
    XCTAssertEqual(
      TerminalInput.scrollMods(precise: true, momentum: .changed),
      1 | Int32(GHOSTTY_MOUSE_MOMENTUM_CHANGED.rawValue) << 1)
  }

  func testViewWithoutSurfaceTracksCompositionAndIgnoresActions() throws {
    let view = TerminalInputView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
    XCTAssertTrue(view.acceptsFirstResponder)
    XCTAssertFalse(view.isFocused)
    XCTAssertFalse(view.perform("copy_to_clipboard"))
    view.copy(nil)
    view.paste(nil)
    view.selectAll(nil)

    XCTAssertFalse(view.hasMarkedText())
    view.setMarkedText("ㅎ", selectedRange: NSRange(), replacementRange: NSRange())
    XCTAssertTrue(view.hasMarkedText())
    XCTAssertEqual(view.markedRange(), NSRange(location: 0, length: 1))
    view.setMarkedText(
      NSAttributedString(string: "한글"), selectedRange: NSRange(), replacementRange: NSRange())
    XCTAssertEqual(view.markedRange(), NSRange(location: 0, length: 2))
    view.unmarkText()
    XCTAssertFalse(view.hasMarkedText())

    let copy = NSMenuItem(
      title: "Copy", action: #selector(TerminalInputView.copy(_:)), keyEquivalent: "")
    XCTAssertFalse(view.validateMenuItem(copy))
    let menu = try XCTUnwrap(view.menu(for: try key("a")))
    XCTAssertEqual(menu.items.map(\.title), ["Copy", "Paste", "Select All"])
  }
}
