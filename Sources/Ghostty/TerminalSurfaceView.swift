import AppKit
import GhosttyKit

@MainActor
protocol TerminalSurfaceViewDelegate: AnyObject {
    func surfaceTitleDidChange(_ surface: TerminalSurfaceView)
    func surfaceDirectoryDidChange(_ surface: TerminalSurfaceView)
    func surfaceDidFocus(_ surface: TerminalSurfaceView)
}

struct TerminalSurfaceConfiguration {
    var workingDirectory: String?
    var command: String?
    var fontSize: Float = 0
    var environment: [String: String] = [:]

    func withCValue<T>(view: NSView, _ body: (inout ghostty_surface_config_s) -> T) -> T {
        var config = ghostty_surface_config_new()
        config.platform_tag = GHOSTTY_PLATFORM_MACOS
        config.platform = ghostty_platform_u(
            macos: ghostty_platform_macos_s(
                nsview: Unmanaged.passUnretained(view).toOpaque()))
        config.userdata = Unmanaged.passUnretained(view).toOpaque()
        config.scale_factor = Double(view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        config.font_size = fontSize
        config.context = GHOSTTY_SURFACE_CONTEXT_WINDOW
        let strings = environment.map { (key: strdup($0.key), value: strdup($0.value)) }
        defer {
            strings.forEach {
                free($0.key); free($0.value)
            }
        }
        var envVars = strings.map { ghostty_env_var_s(key: $0.key, value: $0.value) }
        return workingDirectory.withCString { cwd in
            config.working_directory = cwd
            return command.withCString { cmd in
                config.command = cmd
                return envVars.withUnsafeMutableBufferPointer { buffer in
                    config.env_vars = buffer.baseAddress
                    config.env_var_count = buffer.count
                    return body(&config)
                }
            }
        }
    }
}

/// One terminal. Ghostty renders into this view with its own Metal layer and
/// runs the shell on its own threads. This class forwards AppKit events to
/// libghostty and exposes the state Ghostty reports back (title, pwd, cell size).
///
/// Input handling is adapted from Ghostty's SurfaceView_AppKit.swift.
final class TerminalSurfaceView: NSView {
    let id: UUID
    weak var delegate: TerminalSurfaceViewDelegate?
    /// Held, so the runtime's app outlives this terminal's surface.
    private(set) var runtime: GhosttyRuntime?
    private(set) var surface: ghostty_surface_t?
    /// Unopened restored panes need their identity and directory, but no shell or renderer.
    private var pendingConfiguration: TerminalSurfaceConfiguration?
    /// The directory the shell was started in, until the shell reports its own.
    let initialWorkingDirectory: String?

    private(set) var title = "" {
        didSet { if title != oldValue { delegate?.surfaceTitleDidChange(self) } }
    }
    var pwd: String? {
        didSet { if pwd != oldValue { delegate?.surfaceDirectoryDidChange(self) } }
    }

    var workingDirectory: String? {
        pwd ?? initialWorkingDirectory
    }

    private var titleTimer: Timer?
    var cellSizeInPixels = NSSize.zero {
        didSet { scrollbar.cellHeight = cellSize.height }
    }

    /// Ghostty reports cells in pixels. Converting on read keeps the value right
    /// for surfaces that were sized before they had a window, and across moves
    /// between displays with different scales.
    var cellSize: NSSize {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        return NSSize(width: cellSizeInPixels.width / scale, height: cellSizeInPixels.height / scale)
    }
    /// Whether keystrokes go to this terminal: it is its window's first
    /// responder and that window is the key window. A terminal in a window in
    /// the background is not focused, so its cursor, focus reports and secure
    /// input behave as they would in any other background window.
    private(set) var focused = false
    private var isFirstResponder = false

    var cursor: NSCursor = .iBeam
    private var dimColor: NSColor?
    private lazy var dimOverlay = PassthroughView()
    private lazy var scrollbar = TerminalScrollbar()
    /// Whether the pane should show that secure keyboard entry is on.
    private(set) var indicatesSecureInput = false {
        didSet { if indicatesSecureInput != oldValue { onSecureInputIndication?(indicatesSecureInput) } }
    }
    var onSecureInputIndication: ((Bool) -> Void)?
    var markedText = NSMutableAttributedString()
    var keyTextAccumulator: [String]?
    var lastPerformKeyEvent: TimeInterval?
    var leftButtonPressed = false
    private var eventMonitor: Any?
    private lazy var windowObserver = TerminalWindowObserver(
        screenChanged: { [weak self] in self?.updateDisplay() },
        focusChanged: { [weak self] in self?.updateFocus() },
        occlusionChanged: { [weak self] in self?.updateOcclusion() })
    private var secureInputObserver: NSObjectProtocol?
    var searchBar: SearchBarView?
    lazy var linkPreview = LinkPreviewView()
    var searchDebounce: Timer?
    /// Clipboard requests waiting for the user's answer.
    var pendingClipboardRequests: Set<UnsafeMutableRawPointer> = []

    override var acceptsFirstResponder: Bool { true }

    init(runtime: GhosttyRuntime, id: UUID = UUID(), configuration: TerminalSurfaceConfiguration = .init(), startImmediately: Bool = true) {
        self.id = id
        self.runtime = runtime
        self.initialWorkingDirectory = configuration.workingDirectory
        self.pendingConfiguration = configuration
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        if startImmediately { start() }
    }

    private func start() {
        guard let configuration = pendingConfiguration, let runtime else { return }
        pendingConfiguration = nil

        // Command key-ups never reach the responder chain, and a click on an
        // unfocused surface should move focus without also reaching the shell.
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyUp, .leftMouseDown, .leftMouseUp]) { [weak self] event in
            self?.handleLocalEvent(event) ?? event
        }
        let center = NotificationCenter.default
        secureInputObserver = center.addObserver(forName: SecureInput.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.updateSecureInputBadge()
        }

        surface = configuration.withCValue(view: self) { config in
            ghostty_surface_new(runtime.app, &config)
        }
        if let surface {
            ghostty_surface_set_occlusion(surface, false)
            ghostty_surface_set_focus(surface, false)
            ghostty_surface_set_color_scheme(surface, runtime.colorScheme)
        }
        runtime.register(self)
        updateTrackingAreas()

        dimOverlay.wantsLayer = true
        setDimColor(dimColor)
        dimOverlay.frame = bounds
        dimOverlay.autoresizingMask = [.width, .height]
        addSubview(dimOverlay)

        linkPreview.install(in: self)
        registerForDraggedTypes([.fileURL, .URL, .string])

        scrollbar.frame = bounds
        scrollbar.autoresizingMask = [.width, .height]
        scrollbar.isHidden = !runtime.config.showsScrollbar
        scrollbar.onScrollToRow = { [weak self] row in self?.perform(action: "scroll_to_row:\(row)") }
        addSubview(scrollbar)
    }

    /// Set while the shell is reading a password, detected by Ghostty from the
    /// terminal's echo mode.
    var passwordInput = false {
        didSet {
            guard passwordInput != oldValue else { return }
            if passwordInput {
                SecureInput.shared.setScoped(ObjectIdentifier(self), focused: focused)
            } else {
                SecureInput.shared.removeScoped(ObjectIdentifier(self))
            }
        }
    }

    private func updateSecureInputBadge() {
        let indicate = runtime?.config.secureInputIndication ?? true
        indicatesSecureInput = indicate && focused && SecureInput.shared.enabled
    }

    /// Tints the pane to show it is not the focused split. Pass nil to clear.
    func setDimColor(_ color: NSColor?) {
        dimColor = color
        guard surface != nil else { return }
        dimOverlay.layer?.backgroundColor = color?.cgColor
        dimOverlay.isHidden = color == nil
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        titleTimer?.invalidate()
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        if let secureInputObserver { NotificationCenter.default.removeObserver(secureInputObserver) }
        searchDebounce?.invalidate()
        if passwordInput { SecureInput.shared.removeScoped(ObjectIdentifier(self)) }
        if let surface {
            // libghostty frees a request's state only when it is answered.
            for state in pendingClipboardRequests {
                ghostty_surface_deny_clipboard_request(surface, state)
            }
            ghostty_surface_free(surface)
        }
    }

    static func from(userdata: UnsafeMutableRawPointer?) -> TerminalSurfaceView {
        Unmanaged<TerminalSurfaceView>.fromOpaque(userdata!).takeUnretainedValue()
    }

    static func from(surface: ghostty_surface_t) -> TerminalSurfaceView? {
        ghostty_surface_userdata(surface).map { Unmanaged<TerminalSurfaceView>.fromOpaque($0).takeUnretainedValue() }
    }

    /// Shells often set the title several times in a row while starting up, so
    /// rapid changes are coalesced to avoid flicker.
    func setTitle(_ newTitle: String) {
        titleTimer?.invalidate()
        titleTimer = Timer.scheduledTimer(withTimeInterval: 0.075, repeats: false) { [weak self] _ in
            self?.title = newTitle
        }
    }

    var needsConfirmQuit: Bool {
        guard let surface else { return false }
        return ghostty_surface_needs_confirm_quit(surface)
    }

    /// Flow's own parts of a terminal; libghostty updates the rest.
    func configDidChange(_ config: GhosttyConfig) {
        guard surface != nil else { return }
        scrollbar.isHidden = !config.showsScrollbar
    }

    /// Runs a keybinding action by name, e.g. `copy_to_clipboard` or `scroll_to_top`.
    @discardableResult
    func perform(action: String) -> Bool {
        guard let surface else { return false }
        return action.withCString { ghostty_surface_binding_action(surface, $0, UInt(action.utf8.count)) }
    }

    // MARK: Layout and focus

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { start() }
        windowObserver.observe(window)
        updateWindowState()
    }

    /// Ghostty draws a started terminal into a layer of its own. One yet to
    /// start shows the terminal's background rather than whatever is behind
    /// the window.
    override func draw(_ dirtyRect: NSRect) {
        guard surface == nil, let config = runtime?.config else { return }
        config.backgroundColor.withAlphaComponent(config.backgroundOpacity).setFill()
        dirtyRect.intersection(bounds).fill()
    }

    private func updateWindowState() {
        updateDisplay()
        updateOcclusion()
        // Being detached while first responder loses focus without a
        // resignFirstResponder call, so the state is re-derived here.
        isFirstResponder = window?.firstResponder === self
        updateFocus()
    }

    /// Hidden surfaces (other tabs, other workspaces, covered windows) tell
    /// Ghostty to stop rendering until they are visible again.
    private func updateOcclusion() {
        guard let surface else { return }
        let visible = window?.occlusionState.contains(.visible) ?? false
        ghostty_surface_set_occlusion(surface, visible)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        sendSize(newSize)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        scrollbar.cellHeight = cellSize.height
        updateDisplay()
    }

    private func updateDisplay() {
        guard let window, let surface else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = window.backingScaleFactor
        CATransaction.commit()

        ghostty_surface_set_display_id(surface, window.screen?.displayID ?? 0)
        ghostty_surface_set_content_scale(surface, window.backingScaleFactor, window.backingScaleFactor)
        sendSize(frame.size)
    }

    private func sendSize(_ size: NSSize) {
        guard let surface, size.width > 0, size.height > 0 else { return }
        let backing = convertToBacking(size)
        ghostty_surface_set_size(surface, UInt32(backing.width), UInt32(backing.height))
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            isFirstResponder = true
            updateFocus()
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted {
            isFirstResponder = false
            updateFocus()
        }
        return accepted
    }

    private func updateFocus() {
        let focused = isFirstResponder && window?.isKeyWindow == true
        guard let surface, self.focused != focused else { return }
        self.focused = focused
        ghostty_surface_set_focus(surface, focused)
        if passwordInput {
            SecureInput.shared.setScoped(ObjectIdentifier(self), focused: focused)
        }
        updateSecureInputBadge()
        if focused { delegate?.surfaceDidFocus(self) }
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        // activeAlways so mouse reports keep flowing to unfocused surfaces.
        addTrackingArea(
            NSTrackingArea(
                rect: frame,
                options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeAlways],
                owner: self,
                userInfo: nil))
    }

    @IBAction func copy(_ sender: Any?) {
        perform(action: "copy_to_clipboard")
    }

    @IBAction func paste(_ sender: Any?) {
        perform(action: "paste_from_clipboard")
    }

    @IBAction override func selectAll(_ sender: Any?) {
        perform(action: "select_all")
    }

    @IBAction func increaseFontSize(_ sender: Any?) {
        perform(action: "increase_font_size:1")
    }

    @IBAction func decreaseFontSize(_ sender: Any?) {
        perform(action: "decrease_font_size:1")
    }

    @IBAction func resetFontSize(_ sender: Any?) {
        perform(action: "reset_font_size")
    }

    @IBAction func toggleSplitZoom(_ sender: Any?) {
        perform(action: "toggle_split_zoom")
    }

    @IBAction func findInScrollback(_ sender: Any?) {
        perform(action: "start_search")
    }

    @IBAction func findNext(_ sender: Any?) {
        perform(action: "navigate_search:next")
    }

    @IBAction func findPrevious(_ sender: Any?) {
        perform(action: "navigate_search:previous")
    }

    @IBAction func useSelectionForFind(_ sender: Any?) {
        perform(action: "search_selection")
    }

    func setColorScheme(_ scheme: ghostty_color_scheme_e) {
        guard let surface else { return }
        ghostty_surface_set_color_scheme(surface, scheme)
    }

    func setHoveredLink(_ url: String?) {
        linkPreview.url = url
    }

    func setScrollbar(total: Int, offset: Int, visibleRows: Int) {
        scrollbar.update(total: total, offset: offset, visibleRows: visibleRows)
    }
}

/// A view that never takes mouse events, so overlays don't block the terminal.
final class PassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
