import AppKit
import Carbon
import GhosttyKit

final class TerminalView: TerminalInputView {
  private var runtime: GhosttyRuntime?
  private var focused = false
  private var password = false
  private var secure = false
  var pendingClipboardRequests: Set<UnsafeMutableRawPointer> = []
  private(set) var statuses = ProgramStatuses() {
    didSet { window?.subtitle = statuses.subtitle }
  }
  /// Notifications, progress and finished commands, as Ghostty reports them.
  /// Called inside Ghostty's callback, so it must not stop the terminal.
  var onEvent: ((TerminalEvent) -> Void)?

  static func from(_ data: UnsafeMutableRawPointer?) -> TerminalView? {
    data.map { Unmanaged<TerminalView>.fromOpaque($0).takeUnretainedValue() }
  }

  func start(_ runtime: GhosttyRuntime, command: String? = nil) throws {
    guard surface == nil, let window else { throw GhosttyRuntime.Failure.surface }
    self.runtime = runtime
    updateAppearance()
    var config = ghostty_surface_config_new()
    config.platform_tag = GHOSTTY_PLATFORM_MACOS
    config.userdata = Unmanaged.passUnretained(self).toOpaque()
    config.platform = ghostty_platform_u(macos: ghostty_platform_macos_s(nsview: config.userdata))
    config.scale_factor = window.backingScaleFactor
    config.context = GHOSTTY_SURFACE_CONTEXT_WINDOW
    surface = "TERM_PROGRAM".withCString { key in
      "Flow".withCString { name in
        var variable = ghostty_env_var_s(key: key, value: name)
        return withUnsafeMutablePointer(to: &variable) { pointer in
          config.env_vars = pointer
          config.env_var_count = 1
          guard let command else { return ghostty_surface_new(runtime.app, &config) }
          return command.withCString {
            config.command = $0
            return ghostty_surface_new(runtime.app, &config)
          }
        }
      }
    }
    guard let surface else { throw GhosttyRuntime.Failure.surface }
    ghostty_surface_set_focus(surface, false)
    updateTrackingAreas()
    updateAppearance()
    updateDisplay()
    updateVisibility()
    updateFocus()
  }

  func stop() {
    guard let surface else { return }
    for state in pendingClipboardRequests { ghostty_surface_deny_clipboard_request(surface, state) }
    pendingClipboardRequests.removeAll()
    focused = false
    password = false
    updateSecureInput()
    self.surface = nil
    ghostty_surface_free(surface)
    runtime = nil
    statuses = ProgramStatuses()
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil { stop() }
    super.viewWillMove(toWindow: newWindow)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateAppearance()
  }

  private func updateAppearance() {
    guard let runtime else { return }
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
    guard let surface, let window else { return }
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
    guard let surface else { return }
    let size = convertToBacking(bounds.size)
    guard size.width >= 1, size.height >= 1 else { return }
    ghostty_surface_set_size(surface, UInt32(size.width), UInt32(size.height))
  }

  func updateVisibility() {
    if let surface {
      ghostty_surface_set_occlusion(surface, window?.occlusionState.contains(.visible) == true)
    }
  }

  func updateFocus() {
    let active = isFocused
    guard let surface, active != focused else { return }
    focused = active
    ghostty_surface_set_focus(surface, active)
    updateSecureInput()
  }

  private func updateSecureInput() {
    let enable = focused && password
    guard enable != secure else { return }
    if (enable ? EnableSecureEventInput() : DisableSecureEventInput()) == noErr { secure = enable }
  }

  // AppKit can free the surface during close. Let the current Ghostty callback unwind first.
  func requestClose() {
    DispatchQueue.main.async { [weak self] in self?.window?.performClose(nil) }
  }

  func handle(_ action: ghostty_action_s) -> Bool {
    switch action.tag {
    case GHOSTTY_ACTION_PROGRAM_STATUS:
      guard let report = action.action.program_status.report,
        let status = ProgramStatus(report.pointee)
      else { return false }
      statuses.apply(status)
    case GHOSTTY_ACTION_DESKTOP_NOTIFICATION, GHOSTTY_ACTION_PROGRESS_REPORT,
      GHOSTTY_ACTION_COMMAND_FINISHED:
      guard let event = TerminalEvent(action) else { return false }
      onEvent?(event)
    case GHOSTTY_ACTION_SET_TITLE:
      let title = action.action.set_title.title.map { String(cString: $0) } ?? ""
      window?.title = title.isEmpty ? "Flow" : title
    case GHOSTTY_ACTION_CLOSE_WINDOW, GHOSTTY_ACTION_CLOSE_TAB, GHOSTTY_ACTION_CLOSE_ALL_WINDOWS:
      requestClose()
    case GHOSTTY_ACTION_TOGGLE_FULLSCREEN:
      window?.toggleFullScreen(nil)
    case GHOSTTY_ACTION_RING_BELL:
      NSSound.beep()
    case GHOSTTY_ACTION_SECURE_INPUT:
      switch action.action.secure_input {
      case GHOSTTY_SECURE_INPUT_ON: password = true
      case GHOSTTY_SECURE_INPUT_OFF: password = false
      case GHOSTTY_SECURE_INPUT_TOGGLE: password.toggle()
      default: return false
      }
      updateSecureInput()
    case GHOSTTY_ACTION_MOUSE_SHAPE:
      setMouseShape(action.action.mouse_shape)
    case GHOSTTY_ACTION_MOUSE_VISIBILITY:
      setMouseVisibility(action.action.mouse_visibility)
    default: return false
    }
    return true
  }
}
