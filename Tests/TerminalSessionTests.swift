import AppKit
import Carbon
import GhosttyKit
import XCTest

@MainActor
final class TerminalSessionTests: XCTestCase {
  func withShell(
    _ script: String,
    check: (TerminalTestWindow, TerminalView, ghostty_surface_t) async throws -> Void
  ) async throws {
    _ = NSApplication.shared
    let runtime = try await GhosttyRuntime()
    let frame = NSRect(x: 0, y: 0, width: 600, height: 320)
    let window = TerminalTestWindow(
      contentRect: frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    let view = TerminalView(frame: frame)
    window.isReleasedWhenClosed = false
    // AppKit orders even a hidden window on screen when a sheet opens.
    window.alphaValue = 0
    view.autoresizingMask = [.width, .height]
    window.contentView?.addSubview(view)
    defer {
      view.stop()
      if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) }
      window.close()
    }
    let quoted = script.replacingOccurrences(of: "'", with: "'\\''")
    try view.start(runtime, command: "/bin/sh -c '\(quoted)'")
    try await check(window, view, XCTUnwrap(view.surface))
  }

  func testCommandHoverShowsLinkPreviewWithoutInterceptingTheMouse() async throws {
    let script = #"printf '\033[2J\033[Hhttps://example.com\033]2;ready\007'; read -r line"#
    try await withShell(script) { window, view, surface in
      try await waitFor("link text") { window.title == "ready" }
      let parent = try XCTUnwrap(view.superview)
      @MainActor func command(_ flags: NSEvent.ModifierFlags) throws {
        let change = try XCTUnwrap(
          NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 1,
            windowNumber: window.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(kVK_Command)))
        view.flagsChanged(with: change)
      }
      ghostty_surface_mouse_pos(surface, 24, 10, GHOSTTY_MODS_NONE)
      XCTAssertNil(view.hoveredLink)
      try command(.command)
      XCTAssertEqual(view.cursor, .pointingHand)
      try await waitFor("hover preview") { view.linkPreview?.superview === parent }
      XCTAssertEqual(view.linkPreview?.rootView.url, "https://example.com")
      XCTAssertTrue(parent.hitTest(NSPoint(x: 8, y: 8)) === view)
      try command([])
      XCTAssertNil(view.linkPreview)
      try command(.command)
      try await waitFor("preview under a stationary pointer") { view.linkPreview != nil }
      ghostty_surface_mouse_pos(surface, -1, -1, GHOSTTY_MODS_NONE)
      try await waitFor("preview removal") { view.linkPreview == nil }
    }
  }

  func testCommandClickOpensDetectedAndExplicitLinksThroughGhostty() async throws {
    let script = #"""
      printf '\033]7;file://localhost/private/etc\007\033[2J\033[H'
      printf 'https://example.com/page\n./hosts\n/Users\n'
      printf '\033]8;;https://example.org/actual\033\\display label\033]8;;\033\\\n'
      printf '\033]8;;/Users\033\\no scheme\033]8;;\033\\\033]2;ready\007'
      read -r line
      """#
    try await withShell(script) { window, view, surface in
      var decisions: [UntrustedURL.Decision] = []
      view.presentLink = { decisions.append($0.decision) }
      try await waitFor("link targets") { window.title == "ready" }
      let height = view.convertFromBacking(
        NSSize(width: 1, height: Int(ghostty_surface_size(surface).cell_height_px))
      ).height
      @MainActor func click(_ row: Int, flags: NSEvent.ModifierFlags, moveFirst: Bool = true) throws
      {
        let point = NSPoint(x: 23, y: view.bounds.height - height * (CGFloat(row) + 0.5))
        @MainActor func event(_ type: NSEvent.EventType) throws -> NSEvent {
          try XCTUnwrap(
            NSEvent.mouseEvent(
              with: type, location: point, modifierFlags: flags, timestamp: 1,
              windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
              pressure: 0))
        }
        // AppKit can deliver a click without an intervening mouseMoved.
        if moveFirst { view.mouseMoved(with: try event(.mouseMoved)) }
        view.mouseDown(with: try event(.leftMouseDown))
        view.mouseUp(with: try event(.leftMouseUp))
      }
      try click(1, flags: [])
      XCTAssertNil(view.hoveredLink)
      let targets: [UntrustedURL.Decision] = [
        .allow(try XCTUnwrap(URL(string: "https://example.com/page"))),
        .allow(URL(filePath: "/etc/hosts")),
        .allow(try XCTUnwrap(URL(string: "file:///Users"))),
        .allow(try XCTUnwrap(URL(string: "https://example.org/actual"))),
        .deny(.malformedURL),
      ]
      for (row, target) in targets.enumerated() {
        try click(row, flags: .command, moveFirst: row != 2)
        try await waitFor("link on row \(row)") { decisions.count > row }
        XCTAssertEqual(decisions.last, target)
        if row == 1 {
          try await waitFor("relative path preview") {
            view.linkPreview?.rootView.url == "/etc/hosts"
          }
        }
        if row == 3 { XCTAssertEqual(view.hoveredLink, "https://example.org/actual") }
      }
      XCTAssertEqual(decisions, targets)
    }
  }

  func testBellMarksTitleUntilFocusReturns() async throws {
    try await withShell(#"printf '\033]2;test\007\a'; read -r line"#) { window, view, _ in
      try await waitFor("bell in window title") { window.title == "🔔 test" }
      XCTAssertTrue(window.makeFirstResponder(view))
      window.focused = true
      view.updateFocus()
      XCTAssertEqual(window.title, "test")
    }
  }

  func testSecureInputTracksPasswordModeFocusAndShutdown() async throws {
    // The system flag includes every app, so an existing owner would hide our transitions.
    try XCTSkipIf(IsSecureEventInputEnabled(), "Another application has secure input enabled")
    let command = #"""
      stty icanon echo
      printf '\033]2;ready\007'
      read -r line
      stty -echo
      printf '\033]2;password\007'
      read -r line
      stty echo
      printf '\033]2;restored\007'
      read -r line
      stty -echo
      printf '\033]2;closing\007'
      read -r line
      """#
    try await withShell(command) { window, view, surface in
      XCTAssertTrue(window.makeFirstResponder(view))
      window.focused = true
      view.updateFocus()
      XCTAssertTrue(view.isFocused)
      try await waitFor("initial prompt") { window.title == "ready" }
      XCTAssertFalse(IsSecureEventInputEnabled())
      ghostty_surface_text(surface, "\r", 1)
      try await waitFor("password prompt") {
        window.title == "password" && IsSecureEventInputEnabled()
      }
      window.focused = false
      view.updateFocus()
      XCTAssertFalse(IsSecureEventInputEnabled())
      window.focused = true
      view.updateFocus()
      XCTAssertTrue(IsSecureEventInputEnabled())
      ghostty_surface_text(surface, "\r", 1)
      try await waitFor("echo restored") {
        window.title == "restored" && !IsSecureEventInputEnabled()
      }
      ghostty_surface_text(surface, "\r", 1)
      try await waitFor("second password prompt") {
        window.title == "closing" && IsSecureEventInputEnabled()
      }
      view.stop()
      XCTAssertFalse(IsSecureEventInputEnabled())
    }
  }

  // The child only reads bytes. A title change acknowledges exactly what reached the PTY.
  private let reader = #"""
    stty raw -echo
    receive() {
      bytes=$(dd bs=1 count="$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')
      printf '\033]2;%s\007' "$bytes"
    }
    """#

  private func paste(_ text: String, into surface: ghostty_surface_t) {
    text.withCString { ghostty_surface_paste_text(surface, $0, UInt(text.utf8.count)) }
  }

  // Use the real AppKit destination callbacks with an isolated pasteboard.
  private final class Drag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var draggingDestinationWindow: NSWindow?
    let draggingSourceOperationMask: NSDragOperation = .copy
    let draggingLocation = NSPoint.zero
    let draggedImageLocation = NSPoint.zero
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    let draggingSequenceNumber = 1
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    let springLoadingHighlight: NSSpringLoadingHighlight = .none
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
      options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
      searchOptions: [NSPasteboard.ReadingOptionKey: Any],
      using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
  }

  func testDropPastesEscapedFileAndFolderInOrder() async throws {
    let paths = #"/tmp/café\ \(1\).txt /tmp/my\ folder"#
    let expected = "\u{1b}[200~\(paths)\u{1b}[201~"
    let hex = expected.utf8.map { String(format: "%02x", $0) }.joined()
    let command =
      reader + "\n" + #"""
        printf '\033[?2004h\033]2;ready\007'
        receive \#(expected.utf8.count)
        receive 1
        """#
    try await withShell(command) { window, view, _ in
      try await waitFor("drop reader") { window.title == "ready" }
      let drag = Drag()
      let board = drag.draggingPasteboard
      defer { board.releaseGlobally() }
      let file = NSPasteboardItem()
      file.setString("file:///tmp/caf%C3%A9%20(1).txt", forType: .fileURL)
      file.setString("display name", forType: .string)
      let folder = NSPasteboardItem()
      folder.setString("file:///tmp/my%20folder/", forType: .fileURL)
      XCTAssertTrue(board.writeObjects([file, folder]))
      XCTAssertEqual(view.draggingEntered(drag), .copy)
      XCTAssertTrue(view.performDragOperation(drag))
      board.clearContents()
      try await waitFor("one bracketed paste with both full paths") { window.title == hex }
      XCTAssertNil(window.attachedSheet)
      view.sendCommitted("x")
      try await waitFor("no extra bytes after the drop") { window.title == "78" }
    }
  }

  func testDropRespectsPasteProtectionAndRejectsUnsupportedData() async throws {
    let command =
      reader + "\n" + #"""
        printf '\033[?2004l\033]2;ready\007'
        receive 1
        """#
    try await withShell(command) { window, view, _ in
      try await waitFor("drop reader") { window.title == "ready" }
      let drag = Drag()
      let board = drag.draggingPasteboard
      defer { board.releaseGlobally() }
      board.setData(Data([0]), forType: .png)
      XCTAssertEqual(view.draggingEntered(drag), [])
      XCTAssertFalse(view.performDragOperation(drag))
      board.clearContents()
      board.setString("file:///tmp/a%0Ab", forType: .fileURL)
      XCTAssertTrue(view.performDragOperation(drag))
      try await waitFor("paste warning for a newline in a filename") { window.attachedSheet != nil }
      let sheet = try XCTUnwrap(window.attachedSheet)
      window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
      try await waitFor("canceled drop") { view.pendingClipboardRequests.isEmpty }
      board.clearContents()
      board.setString("x", forType: .string)
      XCTAssertEqual(view.draggingEntered(drag), .copy)
      XCTAssertTrue(view.performDragOperation(drag))
      try await waitFor("only x reached the shell") { window.title == "78" }
      view.stop()
      XCTAssertEqual(view.draggingEntered(drag), [])
      XCTAssertFalse(view.performDragOperation(drag))
    }
  }

  func testCompositionOnlySendsCommittedText() async throws {
    let command =
      reader + "\n" + #"""
        printf '\033[?2004h\033]2;ready\007'
        receive 5
        """#
    try await withShell(command) { window, view, _ in
      try await waitFor("composition reader") { window.title == "ready" }
      for (preedit, committed) in [("ㅎ", "한"), ("´", "é")] {
        view.setMarkedText(preedit, selectedRange: NSRange(), replacementRange: NSRange())
        XCTAssertTrue(view.hasMarkedText())
        view.unmarkText()
        view.sendCommitted(committed)
      }
      try await waitFor("한é without preedit or paste brackets") { window.title == "ed959cc3a9" }
    }
  }

  func testShortcutPolicyKeepsGhosttyDefaultsForAvailableActions() async throws {
    try await withShell("read -r line") { _, _, surface in
      func binding(
        _ code: Int, _ character: Unicode.Scalar?, _ modifiers: NSEvent.ModifierFlags = .command
      )
        -> ghostty_binding_flags_e?
      {
        var key = ghostty_input_key_s()
        key.action = GHOSTTY_ACTION_PRESS
        key.keycode = UInt32(code)
        key.unshifted_codepoint = character?.value ?? 0
        key.mods = modifiers.ghosttyMods
        var flags = ghostty_binding_flags_e(0)
        return ghostty_surface_key_is_binding(surface, key, &flags) ? flags : nil
      }
      XCTAssertNil(binding(kVK_ANSI_N, "n"))
      XCTAssertNil(binding(kVK_ANSI_Comma, ","))
      XCTAssertNil(binding(kVK_ANSI_W, "w", [.command, .shift, .option]))
      // The physical number key remains a tab shortcut even on a layout where it types "&".
      for flags in [
        binding(kVK_ANSI_1, "&"), binding(kVK_ANSI_9, "9"),
        binding(kVK_ANSI_Equal, "=", [.command, .control]),
        binding(kVK_LeftArrow, nil, [.command, .option]),
        binding(kVK_RightArrow, nil, [.command, .control]),
        binding(kVK_Return, nil, [.command, .shift]),
      ] {
        let value = try XCTUnwrap(flags)
        XCTAssertNotEqual(value.rawValue & GHOSTTY_BINDING_FLAGS_PERFORMABLE.rawValue, 0)
      }
      for flags in [
        binding(kVK_ANSI_W, "w"), binding(kVK_ANSI_Q, "q"), binding(kVK_ANSI_A, "a"),
        binding(kVK_ANSI_C, "c"), binding(kVK_ANSI_V, "v"), binding(kVK_ANSI_Equal, "="),
        binding(kVK_LeftArrow, nil), binding(kVK_Return, nil),
      ] {
        XCTAssertNotNil(flags)
      }
    }
  }

  func testUnsupportedShortcutsReachProgramsUsingTheKittyKeyboardProtocol() async throws {
    let command = #"""
      stty raw -echo
      printf '\033[>1u\033]2;ready\007'
      IFS= read -r input
      bytes=$(printf '%s' "$input" | od -An -tx1 | tr -d ' \n')
      printf '\033]2;received-%s\007' "$bytes"
      """#
    try await withShell(command) { window, view, _ in
      try await waitFor("keyboard reader") { window.title == "ready" }
      window.focused = true
      XCTAssertTrue(window.makeFirstResponder(view))
      view.updateFocus()
      let keys: [(Int, String, NSEvent.ModifierFlags, String)] = [
        (kVK_Tab, "\t", .control, "9;5u"),
        (kVK_Tab, "\t", [.control, .shift], "9;6u"),
        (kVK_ANSI_N, "n", .command, "110;9u"),
        (kVK_ANSI_T, "t", .command, "116;9u"),
        (kVK_ANSI_1, "1", .command, "49;9u"),
        (kVK_ANSI_D, "d", .command, "100;9u"),
        (kVK_ANSI_D, "D", [.command, .shift], "100;10u"),
        (kVK_ANSI_P, "P", [.command, .shift], "112;10u"),
        (kVK_ANSI_I, "i", [.command, .option], "105;11u"),
        (kVK_ANSI_F, "f", .command, "102;9u"),
      ]
      var expected = ""
      for (index, key) in keys.enumerated() {
        let (code, text, flags, report) = key
        let event = try XCTUnwrap(
          NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: Double(index + 1),
            windowNumber: window.windowNumber, context: nil, characters: text,
            charactersIgnoringModifiers: text, isARepeat: false, keyCode: UInt16(code)))
        try XCTSkipUnless(
          event.characters(byApplyingModifiers: []) == text.lowercased(), "Non-QWERTY layout")
        // AppKit offers unclaimed Command shortcuts to the responder a second time.
        if !view.performKeyEquivalent(with: event) {
          XCTAssertTrue(view.performKeyEquivalent(with: event))
        }
        expected += "\u{1B}[" + report
      }
      view.sendCommitted("\n")
      try await waitFor("keyboard reports") { window.title.hasPrefix("received-") }
      XCTAssertEqual(
        window.title, "received-" + expected.utf8.map { String(format: "%02x", $0) }.joined())
    }
  }

  func testOptionBUsesGhosttyLayoutPolicy() async throws {
    let command =
      reader + "\n" + #"""
        printf '\033]2;ready\007'
        receive 3
        """#
    try await withShell(command) { window, view, surface in
      try await waitFor("keyboard reader") { window.title == "ready" }
      let flags = NSEvent.ModifierFlags.option
      let mods = ghostty_surface_key_translation_mods(surface, flags.ghosttyMods)
      let alt = !NSEvent.ModifierFlags(ghosttyMods: mods).contains(.option)
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1,
          windowNumber: window.windowNumber, context: nil, characters: "∫",
          charactersIgnoringModifiers: "b", isARepeat: false, keyCode: UInt16(kVK_ANSI_B)))
      if alt {
        try XCTSkipUnless(event.characters(byApplyingModifiers: []) == "b", "Non-QWERTY layout")
      }
      view.keyDown(with: event)
      if alt { view.sendCommitted("x") }
      try await waitFor("Option-B") { window.title == (alt ? "1b6278" : "e288ab") }
    }
  }

  private final class CloseDelegate: NSObject, NSWindowDelegate {
    let terminal: TerminalView
    var asked = 0
    var closed = 0

    init(_ terminal: TerminalView) { self.terminal = terminal }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
      asked += 1
      return true
    }

    func windowWillClose(_ notification: Notification) {
      closed += 1
      terminal.stop()
    }
  }

  func testShellExitClosesTheWindow() async throws {
    try await checkShellExit(withPaste: false)
  }

  func testShellExitCancelsPendingPasteAndClosesTheWindow() async throws {
    try await checkShellExit(withPaste: true)
  }

  private func checkShellExit(withPaste: Bool) async throws {
    try await withShell("read -r line") { window, view, surface in
      let delegate = CloseDelegate(view)
      window.delegate = delegate
      defer { window.delegate = nil }
      if withPaste {
        paste("a\nb", into: surface)
        let sheet = try XCTUnwrap(window.attachedSheet)
        sheet.alphaValue = 0
        XCTAssertEqual(view.pendingClipboardRequests.count, 1)
      }

      ghostty_surface_text(surface, "\r", 1)
      try await waitFor("shell exit") { ghostty_surface_process_exited(surface) }
      // Ghostty waits for a key before requesting close for an explicit command.
      view.sendCommitted("x")
      try await waitFor("terminal close without manual sheet dismissal") { delegate.closed == 1 }
      XCTAssertEqual(delegate.asked, 1)
      XCTAssertNil(window.attachedSheet)
      XCTAssertTrue(view.pendingClipboardRequests.isEmpty)
      XCTAssertNil(view.surface)
    }
  }

  func testLiveShellKeepsItsPasteConfirmationOnCloseRequest() async throws {
    let command =
      reader + "\n" + #"""
        printf '\033[?2004l\033]2;ready\007'
        receive 1
        receive 1
        """#
    try await withShell(command) { window, view, surface in
      try await waitFor("live shell") { window.title == "ready" }
      paste("a\nb", into: surface)
      let sheet = try XCTUnwrap(window.attachedSheet)
      sheet.alphaValue = 0
      view.requestClose()
      view.sendCommitted("x")
      try await waitFor("only x reached the live shell") { window.title == "78" }
      XCTAssertTrue(window.attachedSheet === sheet)
      XCTAssertEqual(view.pendingClipboardRequests.count, 1)
      window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
      try await waitFor("manual cancellation") { view.pendingClipboardRequests.isEmpty }
    }
  }

  func testStopDeniesPendingPasteEvenIfSheetCompletesLater() async throws {
    try await withShell("read -r line") { window, view, surface in
      paste("a\nb", into: surface)
      let sheet = try XCTUnwrap(window.attachedSheet)
      XCTAssertEqual(view.pendingClipboardRequests.count, 1)
      view.stop()
      XCTAssertTrue(view.pendingClipboardRequests.isEmpty)
      window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
      try await waitFor("sheet dismissal") { window.attachedSheet == nil }
      XCTAssertNil(view.surface)
    }
  }

  func testUnbracketedPasteRequiresConsent() async throws {
    let command =
      reader + "\n" + #"""
        printf '\033[?2004l\033]2;ready\007'
        receive 1
        receive 1
        receive 3
        receive 1
        """#
    try await withShell(command) { window, view, surface in
      try await waitFor("unbracketed mode") { window.title == "ready" }
      paste("a\nb", into: surface)
      let first = try XCTUnwrap(window.attachedSheet)
      XCTAssertEqual(view.pendingClipboardRequests.count, 1)
      view.sendCommitted("x")
      try await waitFor("only x passed while waiting") { window.title == "78" }
      window.endSheet(first, returnCode: .alertFirstButtonReturn)
      try await waitFor("cancel") {
        view.pendingClipboardRequests.isEmpty && window.attachedSheet == nil
      }
      paste("y", into: surface)
      try await waitFor("only y passed after cancel") { window.title == "79" }

      paste("a\nb", into: surface)
      let second = try XCTUnwrap(window.attachedSheet)
      window.endSheet(second, returnCode: .alertSecondButtonReturn)
      try await waitFor("a, carriage return, b") { window.title == "610d62" }
      XCTAssertTrue(view.pendingClipboardRequests.isEmpty)
      paste("z", into: surface)
      try await waitFor("only z passed after approval") { window.title == "7a" }
    }
  }

  func testBracketedPasteFramesMultilineTextAndChecksEmbeddedTerminator() async throws {
    let command =
      reader + "\n" + #"""
        printf '\033[?2004h\033]2;ready\007'
        receive 15
        receive 1
        """#
    try await withShell(command) { window, view, surface in
      try await waitFor("bracketed mode") { window.title == "ready" }
      paste("a\nb", into: surface)
      XCTAssertNil(window.attachedSheet)
      try await waitFor("brackets around a, newline, b") {
        window.title == "1b5b3230307e610a621b5b3230317e"
      }
      paste("a\u{1b}[201~b", into: surface)
      let sheet = try XCTUnwrap(window.attachedSheet)
      window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
      try await waitFor("declined terminator") { view.pendingClipboardRequests.isEmpty }
      view.sendCommitted("x")
      try await waitFor("only x reached the shell") { window.title == "78" }
    }
  }
}
