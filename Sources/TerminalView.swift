import AppKit
import Carbon
import GhosttyKit

final class TerminalView: TerminalInputView {
  private var terminalWindow: TerminalWindow? { window as? TerminalWindow }
  private var runtime: GhosttyRuntime?
  private var focused = false
  static let defaultTitle = "Flow"
  private(set) var terminalTitle = TerminalView.defaultTitle {
    didSet { if terminalTitle != oldValue { updateTitle() } }
  }
  var displayTitle: String { bell ? "🔔 \(terminalTitle)" : terminalTitle }

  private var bell = false {
    didSet { if bell != oldValue { updateTitle() } }
  }
  private(set) var workingDirectory: String? {
    didSet {
      if oldValue != workingDirectory, hoveredLink != nil { updateLinkPreview() }
    }
  }
  private(set) var hoveredLink: String? {
    didSet {
      if oldValue != hoveredLink { updateLinkPreview() }
    }
  }
  var linkPreview: LinkPreview?
  var presentLink = TerminalLink.present
  private var password = false
  private var secure = false
  weak var clipboardSheet: NSWindow?
  var pendingClipboardRequests: Set<UnsafeMutableRawPointer> = []
  private(set) var statuses = ProgramStatuses() {
    didSet { updateTitle() }
  }
  private(set) var unreadNotification: TerminalEvent.Notification?
  private(set) var progress: TerminalEvent.Progress?

  /// The source can be hidden or detached. Never infer it from window focus.
  /// Called inside Ghostty's callback, so it must not stop the terminal.
  var onEvent: ((TerminalView, TerminalEvent) -> Void)?
  var onTitleChange: (() -> Void)?

  static func from(_ data: UnsafeMutableRawPointer?) -> TerminalView? {
    data.map { Unmanaged<TerminalView>.fromOpaque($0).takeUnretainedValue() }
  }

  func start(
    _ runtime: GhosttyRuntime, command: String? = nil, inheriting parent: ghostty_surface_t? = nil
  ) throws {
    guard surface == nil, let window else { throw GhosttyRuntime.Failure.surface }
    self.runtime = runtime
    updateAppearance()
    var config =
      parent.map { ghostty_surface_inherited_config($0, GHOSTTY_SURFACE_CONTEXT_SPLIT) }
      ?? ghostty_surface_config_new()
    // The embedded runtime duplicates the inherited directory with its own allocator.
    defer {
      if let directory = config.working_directory {
        ghostty_string_free(.init(ptr: directory, len: UInt(strlen(directory)), sentinel: true))
      }
    }
    config.platform_tag = GHOSTTY_PLATFORM_MACOS
    config.userdata = Unmanaged.passUnretained(self).toOpaque()
    config.platform = ghostty_platform_u(macos: ghostty_platform_macos_s(nsview: config.userdata))
    config.scale_factor = window.backingScaleFactor
    if let command {
      surface = command.withCString {
        config.command = $0
        return ghostty_surface_new(runtime.app, &config)
      }
    } else {
      surface = ghostty_surface_new(runtime.app, &config)
    }
    guard let surface else { throw GhosttyRuntime.Failure.surface }
    ghostty_surface_set_focus(surface, false)
    updateTrackingAreas()
    updateAttachment()
  }

  func stop() {
    guard let surface else { return }
    for state in pendingClipboardRequests { ghostty_surface_deny_clipboard_request(surface, state) }
    pendingClipboardRequests.removeAll()
    focused = false
    hoveredLink = nil
    workingDirectory = nil
    unreadNotification = nil
    progress = nil
    password = false
    updateSecureInput()
    self.surface = nil
    terminalWindow?.deselect(self)
    ghostty_surface_free(surface)
    runtime = nil
    terminalTitle = Self.defaultTitle
    bell = false
    statuses = ProgramStatuses()
  }

  // AppKit can temporarily remove the view during a layout change. Its owner
  // keeps the view and calls stop() only when closing the terminal.
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow !== window { terminalWindow?.deselect(self) }
    super.viewWillMove(toWindow: newWindow)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    updateAttachment()
  }

  override func viewDidHide() {
    super.viewDidHide()
    terminalWindow?.deselect(self)
    updateAttachment()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    updateAttachment()
  }

  private func updateAttachment() {
    guard let surface else { return }
    if presentingWindow != nil {
      updateAppearance()
      updateDisplay()
      terminalWindow?.terminalDidAppear(self)
    } else {
      hoveredLink = nil
      if let clipboardSheet {
        clipboardSheet.sheetParent?.endSheet(clipboardSheet, returnCode: .cancel)
      }
    }
    updateVisibility()
    updateFocus()
    if presentingWindow != nil { ghostty_surface_refresh(surface) }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateAppearance()
  }

  private func updateAppearance() {
    guard presentingWindow != nil, let runtime else { return }
    let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    let scheme = dark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT
    ghostty_app_set_color_scheme(runtime.app, scheme)
    if let surface { ghostty_surface_set_color_scheme(surface, scheme) }
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    updateDisplay()
  }

  func updateDisplay() {
    guard let surface, let window = presentingWindow else { return }
    let scale = window.backingScaleFactor
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer?.contentsScale = scale
    CATransaction.commit()
    ghostty_surface_set_display_id(
      surface,
      window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 ?? 0)
    ghostty_surface_set_content_scale(surface, scale, scale)
    updateSize()
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    updateSize()
  }

  private func updateSize() {
    guard presentingWindow != nil, let surface else { return }
    let size = convertToBacking(bounds.size)
    guard size.width >= 1, size.height >= 1 else { return }
    ghostty_surface_set_size(surface, UInt32(size.width), UInt32(size.height))
  }

  func updateVisibility() {
    if let surface {
      ghostty_surface_set_occlusion(
        surface, presentingWindow?.occlusionState.contains(.visible) == true)
    }
  }

  override func becomeFirstResponder() -> Bool {
    guard super.becomeFirstResponder() else { return false }
    terminalWindow?.select(self)
    setFocused(presentingWindow?.isKeyWindow == true)
    return true
  }

  override func resignFirstResponder() -> Bool {
    guard super.resignFirstResponder() else { return false }
    // AppKit still names us as the window's first responder during this callback.
    setFocused(false)
    return true
  }

  func updateFocus() {
    setFocused(isFocused)
  }

  private func setFocused(_ active: Bool) {
    guard let surface, active != focused else { return }
    focused = active
    if active {
      bell = false
      unreadNotification = nil
    }
    ghostty_surface_set_focus(surface, active)
    updateSecureInput()
  }

  private func updateTitle() {
    onTitleChange?()
    terminalWindow?.updateTitle(from: self)
  }

  override func keyDown(with event: NSEvent) {
    bell = false
    super.keyDown(with: event)
  }

  private func updateSecureInput() {
    let enable = focused && password
    guard enable != secure else { return }
    if (enable ? EnableSecureEventInput() : DisableSecureEventInput()) == noErr { secure = enable }
  }

  // AppKit can free the surface during close. Let the current Ghostty callback unwind first.
  func requestClose(wholeWindow: Bool = false) {
    guard let surface else { return }
    Task { @MainActor [weak self] in
      guard let self, self.surface == surface else { return }
      if !wholeWindow, let panes = self.terminalWindow?.panes {
        panes.close(self)
        return
      }
      guard let window = self.presentingWindow else {
        if ghostty_surface_process_exited(surface) { self.stop() }
        return
      }
      // AppKit refuses performClose while a sheet is attached. Once the shell
      // exits, its pending request can only be denied.
      if let sheet = window.attachedSheet {
        guard ghostty_surface_process_exited(surface) else { return }
        window.endSheet(sheet, returnCode: .cancel)
      }
      window.performClose(nil)
    }
  }

  func handle(_ action: ghostty_action_s) -> Bool {
    switch action.tag {
    case GHOSTTY_ACTION_PROGRAM_STATUS:
      guard let report = action.action.program_status.report,
        let status = ProgramStatus(report.pointee)
      else { return false }
      statuses.apply(status)
    case GHOSTTY_ACTION_DESKTOP_NOTIFICATION, GHOSTTY_ACTION_PROGRESS_REPORT,
      GHOSTTY_ACTION_COMMAND_FINISHED, GHOSTTY_ACTION_PWD, GHOSTTY_ACTION_COLOR_CHANGE,
      GHOSTTY_ACTION_RENDERER_HEALTH:
      guard let event = TerminalEvent(action) else { return false }
      switch event {
      case .workingDirectory(let path): workingDirectory = path.isEmpty ? nil : path
      case .notification(let notification):
        if !focused { unreadNotification = notification }
      case .progress(let value): progress = value.state == .remove ? nil : value
      case .commandFinished, .color, .rendererHealthy: break
      }
      onEvent?(self, event)
    case GHOSTTY_ACTION_SET_TITLE:
      let title = action.action.set_title.title.map { String(cString: $0) } ?? ""
      terminalTitle = title.isEmpty ? Self.defaultTitle : title
    case GHOSTTY_ACTION_CLOSE_WINDOW, GHOSTTY_ACTION_CLOSE_TAB, GHOSTTY_ACTION_CLOSE_ALL_WINDOWS:
      requestClose(wholeWindow: true)
    case GHOSTTY_ACTION_NEW_SPLIT, GHOSTTY_ACTION_GOTO_SPLIT, GHOSTTY_ACTION_RESIZE_SPLIT,
      GHOSTTY_ACTION_TOGGLE_SPLIT_ZOOM, GHOSTTY_ACTION_EQUALIZE_SPLITS:
      return terminalWindow?.panes?.handle(action, from: self) ?? false
    case GHOSTTY_ACTION_TOGGLE_FULLSCREEN:
      window?.toggleFullScreen(nil)
    case GHOSTTY_ACTION_RING_BELL:
      guard let features = runtime?.bellFeatures else { return false }
      if features.contains(.system) { NSSound.beep() }
      if features.contains(.attention) { NSApp.requestUserAttention(.informationalRequest) }
      bell = features.contains(.title)
    case GHOSTTY_ACTION_SECURE_INPUT:
      switch action.action.secure_input {
      case GHOSTTY_SECURE_INPUT_ON: password = true
      case GHOSTTY_SECURE_INPUT_OFF: password = false
      case GHOSTTY_SECURE_INPUT_TOGGLE: password.toggle()
      default: return false
      }
      updateSecureInput()
    case GHOSTTY_ACTION_MOUSE_OVER_LINK:
      let hover = action.action.mouse_over_link
      hoveredLink =
        hover.len > 0
        ? hover.url.flatMap {
          String(data: Data(bytes: $0, count: hover.len), encoding: .utf8)
        } : nil
    case GHOSTTY_ACTION_OPEN_URL:
      return openLink(Ghostty.Action.OpenURL(c: action.action.open_url))
    case GHOSTTY_ACTION_MOUSE_SHAPE:
      setMouseShape(action.action.mouse_shape)
    case GHOSTTY_ACTION_MOUSE_VISIBILITY:
      setMouseVisibility(action.action.mouse_visibility)
    default: return false
    }
    return true
  }
}
