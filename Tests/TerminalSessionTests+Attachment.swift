import AppKit
import Carbon
import GhosttyKit
import IOSurface
import XCTest

extension TerminalSessionTests {
  private func screenText(_ view: TerminalView, viewport: Bool = false) throws -> String {
    let surface = try XCTUnwrap(view.surface)
    let tag = viewport ? GHOSTTY_POINT_VIEWPORT : GHOSTTY_POINT_SCREEN
    let selection = ghostty_selection_s(
      top_left: .init(tag: tag, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
      bottom_right: .init(tag: tag, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0),
      rectangle: false)
    var text = ghostty_text_s()
    guard ghostty_surface_read_text(surface, selection, &text) else {
      XCTFail("Could not read the terminal")
      return ""
    }
    defer { ghostty_surface_free_text(surface, &text) }
    return String(cString: try XCTUnwrap(text.text))
  }

  func testReattachKeepsTheShellScrollbackAndMetalLayer() async throws {
    let script = #"""
      stty -echo
      printf 'history-start\n'
      i=0
      while [ "$i" -lt 80 ]; do printf 'row-%s\n' "$i"; i=$((i+1)); done
      printf '\033]2;ready-%s\007' "$$"
      read -r saved
      printf 'while detached: %s\n' "$saved"
      printf '\033]2;detached-%s\007\033]7;file://localhost/private/tmp\007' "$$"
      printf '\033]7501;state=working:id=job:app=build\007'
      read -r more
      printf 'resumed: %s %s\n\033]2;resumed-%s\007' "$saved" "$more" "$$"
      read -r done
      """#
    try await withShell(script) { window, view, surface in
      window.simulateVisible = true
      view.updateVisibility()
      try await waitFor("shell ready") { window.title.hasPrefix("ready-") }
      let pid = window.title.dropFirst("ready-".count)
      let layer = try XCTUnwrap(view.layer)
      try await waitFor("initial Metal frame") { layer.contents != nil }
      let firstFrame = try XCTUnwrap(layer.contents as? IOSurface)
      let original = try self.screenText(view)
      XCTAssertTrue(original.contains("history-start"))
      XCTAssertFalse(try self.screenText(view, viewport: true).contains("history-start"))
      view.sendCommitted("par")
      view.removeFromSuperview()
      XCTAssertNil(view.window)
      guard view.surface == surface else { return XCTFail("Detached surface was destroyed") }
      view.sendCommitted("tial\r")
      try await waitFor("output while detached") { view.statuses.records.last?.id == "job" }
      XCTAssertEqual(view.workingDirectory, "/private/tmp")
      XCTAssertTrue(try self.screenText(view).contains("while detached: partial"))
      XCTAssertEqual(window.title, "ready-\(pid)")

      let destination = TerminalTestWindow(
        contentRect: NSRect(x: 0, y: 0, width: 780, height: 400),
        styleMask: [.titled], backing: .buffered, defer: false)
      destination.isReleasedWhenClosed = false
      destination.simulateVisible = true
      defer { destination.close() }
      let parent = try XCTUnwrap(destination.contentView)
      view.frame = parent.bounds
      parent.addSubview(view)
      guard view.surface == surface else { return XCTFail("Reattachment replaced the surface") }
      XCTAssertTrue(view.layer === layer)
      XCTAssertEqual(destination.title, "detached-\(pid)")
      XCTAssertEqual(destination.subtitle, "build · Working")
      let pixels = view.convertToBacking(view.bounds).size
      XCTAssertNotEqual(firstFrame.width, Int(pixels.width))
      try await waitFor("Metal frame sized for the destination") {
        guard let frame = layer.contents as? IOSurface else { return false }
        return frame.width == Int(pixels.width) && frame.height == Int(pixels.height)
      }
      XCTAssertEqual(ghostty_surface_size(surface).width_px, UInt32(pixels.width))
      view.sendCommitted("again\r")
      try await waitFor("same shell after reattaching") { destination.title == "resumed-\(pid)" }
      let restored = try self.screenText(view)
      XCTAssertTrue(restored.contains("history-start"))
      XCTAssertTrue(restored.contains("row-79"))
      XCTAssertTrue(restored.contains("resumed: partial again"))
      view.removeFromSuperview()
      view.stop()
      XCTAssertNil(view.surface)
    }
  }

  func testHiddenContainerKeepsAlternateScreenAndPasteMode() async throws {
    let script = #"""
      stty raw -echo
      printf 'primary-buffer\033[?1049h\033[?2004h\033[Halternate-buffer\033]2;ready\007'
      dd bs=1 count=1 >/dev/null 2>&1
      printf '\r\nbackground-output\033]2;background\007\033]7501;state=working:id=hidden\007'
      packet=$(dd bs=1 count=13 2>/dev/null)
      if [ "$packet" = "$(printf '\033[200~x\033[201~')" ]; then
        printf '\033[?1049l\033]2;restored\007'
      fi
      read -r done
      """#
    try await withShell(script) { window, view, surface in
      try await waitFor("alternate buffer") { window.title == "ready" }
      let parent = try XCTUnwrap(view.superview)
      let size = ghostty_surface_size(surface)
      parent.isHidden = true
      view.setFrameSize(NSSize(width: 30, height: 30))
      XCTAssertEqual(ghostty_surface_size(surface).columns, size.columns)
      view.sendCommitted("a")
      try await waitFor("background output") { view.statuses.records.last?.id == "hidden" }
      XCTAssertEqual(window.title, "ready")
      view.removeFromSuperview()
      XCTAssertEqual(window.title, "ready", "removal")
      guard view.surface == surface else { return XCTFail("Lost the alternate screen") }
      view.frame = parent.bounds
      parent.addSubview(view)
      XCTAssertTrue(parent.isHidden)
      XCTAssertTrue(view.isHiddenOrHasHiddenAncestor)
      XCTAssertEqual(window.title, "ready", "hidden attachment")
      parent.isHidden = false
      XCTAssertEqual(window.title, "background")
      let alternate = try screenText(view)
      XCTAssertTrue(alternate.contains("alternate-buffer"))
      XCTAssertTrue(alternate.contains("background-output"))
      XCTAssertFalse(alternate.contains("primary-buffer"))
      ghostty_surface_paste_text(surface, "x", 1)
      try await waitFor("bracketed paste and primary buffer") { window.title == "restored" }
      XCTAssertTrue(try screenText(view).contains("primary-buffer"))
    }
  }

  func testSecureInputFollowsTheRetainedTerminal() async throws {
    try XCTSkipIf(IsSecureEventInputEnabled(), "Another application has secure input enabled")
    try await withShell("stty icanon -echo; read -r line") { window, view, surface in
      let parent = try XCTUnwrap(view.superview)
      window.focused = true
      XCTAssertTrue(window.makeFirstResponder(view))
      try await waitFor("secure input at password prompt") { IsSecureEventInputEnabled() }
      view.isHidden = true
      XCTAssertFalse(IsSecureEventInputEnabled())
      view.isHidden = false
      XCTAssertTrue(window.makeFirstResponder(view))
      XCTAssertTrue(IsSecureEventInputEnabled())
      view.removeFromSuperview()
      XCTAssertFalse(IsSecureEventInputEnabled())
      parent.addSubview(view)
      XCTAssertTrue(window.makeFirstResponder(view))
      XCTAssertTrue(IsSecureEventInputEnabled())
      XCTAssertEqual(view.surface, surface)
      view.stop()
      XCTAssertFalse(IsSecureEventInputEnabled())
    }
  }

  func testShellExitWhenDetachedReleasesTheSurface() async throws {
    try await withShell("read -r line") { _, view, surface in
      view.removeFromSuperview()
      guard view.surface == surface else { return XCTFail("Detached surface was destroyed") }
      view.sendCommitted("\r")
      try await waitFor("shell exit") { ghostty_surface_process_exited(surface) }
      // Explicit commands wait for a key before Ghostty asks the host to close.
      view.sendCommitted("x")
      try await waitFor("detached terminal close") { view.surface == nil }
    }
  }

  func testDetachingCancelsTheOldWindowsPasteConfirmation() async throws {
    try await withShell("read -r input") { window, view, surface in
      ghostty_surface_paste_text(surface, "a\nb", 3)
      let sheet = try XCTUnwrap(window.attachedSheet)
      sheet.alphaValue = 0
      XCTAssertEqual(view.pendingClipboardRequests.count, 1)
      view.removeFromSuperview()
      try await waitFor("old clipboard sheet dismissed") {
        window.attachedSheet == nil && view.pendingClipboardRequests.isEmpty
      }
      XCTAssertEqual(view.surface, surface)
    }
  }

  func testHideAndUnhideReportVisibilityWithoutClosingTheTerminal() async throws {
    let script = #"""
      stty raw -echo
      printf '\033]2;ready\007'
      read -r start
      printf '\033[?2033h'
      for step in 1 2 3 4 5; do
        report=$(dd bs=1 count=9 2>/dev/null)
        case "$report" in
          "$(printf '\033[?999;1n')") visible=yes ;;
          "$(printf '\033[?999;2n')") visible=no ;;
          *) visible=bad ;;
        esac
        printf '\033]7501;state=working:id=%s-%s\007' "$step" "$visible"
      done
      read -r done
      """#
    try await withShell(script) { window, view, surface in
      try await waitFor("shell ready") { window.title == "ready" }
      let parent = try XCTUnwrap(view.superview)
      window.simulateVisible = true
      view.updateVisibility()
      view.sendCommitted("\n")
      try await waitFor("initial visibility") { view.statuses.records.last?.id == "1-yes" }
      view.isHidden = true
      try await waitFor("hidden") { view.statuses.records.last?.id == "2-no" }
      view.isHidden = false
      try await waitFor("shown") { view.statuses.records.last?.id == "3-yes" }
      view.removeFromSuperview()
      guard view.surface == surface else { return XCTFail("Detached surface was destroyed") }
      try await waitFor("detached") { view.statuses.records.last?.id == "4-no" }
      parent.addSubview(view)
      try await waitFor("reattached") { view.statuses.records.last?.id == "5-yes" }
      XCTAssertEqual(view.surface, surface)
    }
  }
}
