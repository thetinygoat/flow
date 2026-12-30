import AppKit
import Carbon
import GhosttyKit
import XCTest

@MainActor
final class PaneCanvasTests: XCTestCase {
  private func press(
    _ code: Int, _ text: String, in window: NSWindow, modifiers: NSEvent.ModifierFlags = .command
  ) throws {
    let view = try XCTUnwrap(window.firstResponder as? TerminalView)
    let event = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, characters: text,
        charactersIgnoringModifiers: text, isARepeat: false, keyCode: UInt16(code)))
    XCTAssertTrue(view.performKeyEquivalent(with: event))
    view.keyUp(with: event)
  }

  private func withCanvas(_ body: (TerminalTestWindow, PaneCanvas) async throws -> Void)
    async throws
  {
    _ = NSApplication.shared
    let runtime = try await GhosttyRuntime()
    let window = TerminalTestWindow(
      contentRect: CGRect(x: 0, y: 0, width: 960, height: 600),
      styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.focused = true
    let canvas = PaneCanvas(runtime: runtime)
    window.install(canvas)
    defer {
      canvas.stop()
      window.close()
    }
    try await body(window, canvas)
  }

  func testWindowControlsShareTheFirstPaneHeader() async throws {
    try await withCanvas { window, canvas in
      try canvas.open(command: "/bin/sh -c 'read -r line'")
      window.contentView?.superview?.layoutSubtreeIfNeeded()
      canvas.layoutSubtreeIfNeeded()
      XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
      XCTAssertTrue(window.titlebarAppearsTransparent)
      XCTAssertEqual(window.titleVisibility, .hidden)
      XCTAssertEqual(window.alphaValue, 0)
      XCTAssertTrue(canvas.subviews.first === canvas.material)
      XCTAssertEqual(canvas.material.frame, canvas.bounds)
      let pane = try XCTUnwrap(canvas.tree.first)
      let title = try XCTUnwrap(pane.subviews.compactMap { $0 as? NSTextField }.first)
      let titleFrame = title.convert(title.bounds, to: canvas)
      let frameView = try XCTUnwrap(canvas.superview)
      XCTAssertTrue(frameView.subviews.first === canvas)
      XCTAssertEqual(pane.frame, canvas.bounds)
      XCTAssertEqual(pane.layer?.cornerRadius, 0)
      XCTAssertEqual(pane.layer?.backgroundColor?.alpha, 1)
      XCTAssertFalse(title.drawsBackground)
      XCTAssertEqual(titleFrame.midY, ChromeMetrics.windowHeader / 2, accuracy: 1)
      XCTAssertEqual(pane.bounds.maxY - pane.terminal.frame.maxY, ChromeMetrics.windowHeader)
      XCTAssertGreaterThanOrEqual(title.frame.minY, pane.terminal.frame.maxY)
      for kind: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
        let button = try XCTUnwrap(window.standardWindowButton(kind))
        let frame = button.convert(button.bounds, to: canvas)
        if kind == .closeButton {
          XCTAssertEqual(frame.midX, ChromeMetrics.closeButtonCenterX, accuracy: 1)
          window.setContentSize(NSSize(width: 840, height: 510))
          frameView.layoutSubtreeIfNeeded()
          let resized = button.convert(button.bounds, to: canvas)
          XCTAssertEqual(resized.midX, frame.midX, accuracy: 1)
          XCTAssertTrue(
            frameView.hitTest(
              button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: frameView))
              === button)
        }
        XCTAssertLessThan(frame.maxX, titleFrame.minX)
        if frameView.responds(to: NSSelectorFromString("setCustomTitlebarHeight:")) {
          XCTAssertEqual(frame.midY, titleFrame.midY, accuracy: 1)
        }
      }
    }
  }

  func testOnlyTopRowHeadersDragAndZoomTheWindow() async throws {
    try await withCanvas { window, canvas in
      let command = "/bin/sh -c 'read -r line'"
      try canvas.open(command: command)
      let left = try XCTUnwrap(canvas.tree.first)
      try canvas.open(from: left, command: command)
      let right = try XCTUnwrap(canvas.tree.root?.rightmostLeaf())
      try canvas.open(from: right, direction: .down, command: command)
      let lower = try XCTUnwrap(canvas.tree.root?.rightmostLeaf())
      @MainActor func click(_ pane: PaneView, fromTop: CGFloat, count: Int = 1) throws {
        let location = NSPoint(x: pane.bounds.midX, y: pane.bounds.maxY - fromTop)
        pane.mouseDown(
          with: try XCTUnwrap(
            NSEvent.mouseEvent(
              with: .leftMouseDown, location: pane.convert(location, to: nil), modifierFlags: [],
              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
              context: nil, eventNumber: 0, clickCount: count, pressure: 1)))
      }
      for pane in [left, right] {
        XCTAssertEqual(pane.bounds.height - pane.terminal.frame.maxY, ChromeMetrics.windowHeader)
        try click(pane, fromTop: ChromeMetrics.windowHeader / 2)
      }
      XCTAssertEqual(window.windowDrags, 2)
      XCTAssertEqual(lower.bounds.height - lower.terminal.frame.maxY, ChromeMetrics.header)
      try click(lower, fromTop: ChromeMetrics.header / 2)
      XCTAssertTrue(window.firstResponder === lower.terminal)
      XCTAssertEqual(window.windowDrags, 2)
      try click(left, fromTop: ChromeMetrics.windowHeader + 1)
      XCTAssertEqual(window.windowDrags, 2)
      for pane in [left, right] {
        try click(pane, fromTop: ChromeMetrics.windowHeader / 2, count: 2)
        await Task.yield()
        XCTAssertFalse(canvas.tree.isZoomed)
      }
      XCTAssertEqual(window.windowZooms, 2)
      try click(left, fromTop: ChromeMetrics.windowHeader + 1, count: 2)
      await Task.yield()
      XCTAssertFalse(canvas.tree.isZoomed)
      XCTAssertEqual(window.windowZooms, 2)
      try click(lower, fromTop: ChromeMetrics.header / 2, count: 2)
      await Task.yield()
      XCTAssertTrue(window.firstResponder === lower.terminal)
      XCTAssertFalse(canvas.tree.isZoomed)
      XCTAssertEqual(window.windowZooms, 2)
      XCTAssertEqual(window.windowDrags, 2)
    }
  }

  func testPaneTitleFollowsItsOwnTerminalBackground() async throws {
    try await withCanvas { _, canvas in
      try canvas.open(command: #"/bin/sh -c 'printf "\033]11;#ffffff\007"; read -r line'"#)
      let light = try XCTUnwrap(canvas.tree.first)
      try canvas.open(
        from: light, command: #"/bin/sh -c 'printf "\033]11;#000000\007"; read -r line'"#)
      let dark = try XCTUnwrap(canvas.tree.root?.rightmostLeaf())
      try await waitFor("pane backgrounds") {
        light.layer?.backgroundColor?.components?.first == 1
          && dark.layer?.backgroundColor?.components?.first == 0
      }
      for pane in [light, dark] {
        let fields = pane.subviews.filter { $0 is NSTextField || $0 is NSButton }
        XCTAssertFalse(fields.isEmpty)
        for field in fields {
          XCTAssertEqual(
            field.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]),
            pane === light ? .aqua : .darkAqua)
        }
        XCTAssertEqual(pane.terminal.effectiveAppearance, canvas.effectiveAppearance)
      }
    }
  }

  func testSplitBindingsInheritDirectoryFocusAndPreserveParentOnClose() async throws {
    try await withCanvas { window, canvas in
      try canvas.open(
        command:
          #"/bin/sh -c 'cd /private/tmp; printf "\033]7;file://localhost/private/tmp\007\033]2;parent\007"; read -r line'"#
      )
      let first = try XCTUnwrap(canvas.tree.first)
      let original = try XCTUnwrap(first.terminal.surface)
      try await waitFor("reported directory") { first.terminal.workingDirectory == "/private/tmp" }
      try press(kVK_ANSI_D, "d", in: window)
      try await waitFor("right split") { canvas.tree.count == 2 }
      let right = try XCTUnwrap(canvas.tree.root?.rightmostLeaf())
      XCTAssertTrue(window.firstResponder === right.terminal)
      try await waitFor("inherited working directory") {
        right.terminal.workingDirectory == "/private/tmp"
      }
      XCTAssertEqual(right.frame.minX, first.frame.maxX)
      XCTAssertEqual(first.frame.height, right.frame.height)

      try press(kVK_Return, "\r", in: window)
      try await waitFor("best fit below tall pane") { canvas.tree.count == 3 }
      let lower = try XCTUnwrap(canvas.tree.root?.rightmostLeaf())
      XCTAssertEqual(lower.frame.minY, right.frame.maxY)
      XCTAssertEqual(lower.frame.minX, right.frame.minX)
      XCTAssertTrue(window.firstResponder === lower.terminal)
      try await waitFor("new shell prompt") {
        lower.terminal.surface.map { !ghostty_surface_needs_confirm_quit($0) } == true
      }
      try press(kVK_ANSI_W, "w", in: window)
      try await waitFor("close only the bottom pane") { canvas.tree.count == 2 }
      XCTAssertNil(lower.terminal.surface)
      XCTAssertTrue(window.firstResponder === right.terminal)
      XCTAssertEqual(first.terminal.surface, original)
      XCTAssertEqual(first.terminal.terminalTitle, "parent")
      try press(kVK_ANSI_D, "D", in: window, modifiers: [.command, .shift])
      try await waitFor("explicit split down") { canvas.tree.count == 3 }
      XCTAssertEqual(try XCTUnwrap(canvas.tree.root?.rightmostLeaf()).frame.minY, right.frame.maxY)
    }
  }

  func testBalanceResizeNavigateAndZoomKeepSurfacesAlive() async throws {
    try await withCanvas { window, canvas in
      let command = "/bin/sh -c 'read -r line'"
      try canvas.open(command: command)
      let first = try XCTUnwrap(canvas.tree.first)
      try canvas.open(from: first, command: command)
      let second = try XCTUnwrap(canvas.tree.root?.rightmostLeaf())
      try canvas.open(from: second, command: command)
      let third = try XCTUnwrap(canvas.tree.root?.rightmostLeaf())
      XCTAssertEqual(first.frame.width, second.frame.width, accuracy: 1)
      XCTAssertEqual(first.frame.width, third.frame.width, accuracy: 1)
      XCTAssertEqual(first.frame.minX, canvas.bounds.minX)
      XCTAssertEqual(third.frame.maxX, canvas.bounds.maxX)
      XCTAssertEqual(first.frame.maxX, second.frame.minX)
      XCTAssertEqual(second.frame.maxX, third.frame.minX)
      let before = canvas.tree.map { $0.terminal.surface }
      let width = third.frame.width
      XCTAssertTrue(third.terminal.perform("resize_split:left,10"))
      canvas.layoutSubtreeIfNeeded()
      XCTAssertGreaterThan(third.frame.width, width)
      try press(kVK_ANSI_Equal, "=", in: window, modifiers: [.control, .command])
      canvas.layoutSubtreeIfNeeded()
      XCTAssertEqual(third.frame.width, width)
      XCTAssertTrue(third.terminal.perform("goto_split:left"))
      try await waitFor("move left") { window.firstResponder === second.terminal }
      XCTAssertTrue(second.terminal.perform("toggle_split_zoom"))
      try await waitFor("zoom") { canvas.tree.isZoomed }
      canvas.layoutSubtreeIfNeeded()
      XCTAssertTrue(first.isHidden && third.isHidden)
      XCTAssertFalse(second.isHidden)
      XCTAssertTrue(second.isLeading)
      XCTAssertEqual(second.frame, canvas.bounds)
      XCTAssertTrue(second.terminal.perform("toggle_split_zoom"))
      try await waitFor("restore") { !canvas.tree.isZoomed }
      canvas.layoutSubtreeIfNeeded()
      XCTAssertTrue(canvas.tree.allSatisfy { !$0.isHidden })
      XCTAssertEqual(canvas.tree.map { $0.terminal.surface }, before)
      XCTAssertEqual(second.frame.width, width, accuracy: 1)
    }
  }
}
