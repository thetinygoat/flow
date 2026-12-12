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

    private var cursor: NSCursor = .iBeam
    private var dimColor: NSColor?
    private lazy var dimOverlay = PassthroughView()
    private lazy var scrollbar = TerminalScrollbar()
    /// Whether the pane should show that secure keyboard entry is on.
    private(set) var indicatesSecureInput = false {
        didSet { if indicatesSecureInput != oldValue { onSecureInputIndication?(indicatesSecureInput) } }
    }
    var onSecureInputIndication: ((Bool) -> Void)?
    private var markedText = NSMutableAttributedString()
    private var keyTextAccumulator: [String]?
    private var lastPerformKeyEvent: TimeInterval?
    private var leftButtonPressed = false
    private var eventMonitor: Any?
    private lazy var windowObserver = TerminalWindowObserver(
        screenChanged: { [weak self] in self?.updateDisplay() },
        focusChanged: { [weak self] in self?.updateFocus() },
        occlusionChanged: { [weak self] in self?.updateOcclusion() })
    private var secureInputObserver: NSObjectProtocol?
    private var searchBar: SearchBarView?
    private lazy var linkPreview = LinkPreviewView()
    private var searchDebounce: Timer?
    /// Clipboard requests waiting for the user's answer.
    private var pendingClipboardRequests: Set<UnsafeMutableRawPointer> = []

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

    // MARK: Cursor

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    func setMouseShape(_ shape: ghostty_action_mouse_shape_e) {
        switch shape {
        case GHOSTTY_MOUSE_SHAPE_DEFAULT: cursor = .arrow
        case GHOSTTY_MOUSE_SHAPE_TEXT: cursor = .iBeam
        case GHOSTTY_MOUSE_SHAPE_GRAB: cursor = .openHand
        case GHOSTTY_MOUSE_SHAPE_GRABBING: cursor = .closedHand
        case GHOSTTY_MOUSE_SHAPE_POINTER: cursor = .pointingHand
        case GHOSTTY_MOUSE_SHAPE_W_RESIZE: cursor = .resizeLeft
        case GHOSTTY_MOUSE_SHAPE_E_RESIZE: cursor = .resizeRight
        case GHOSTTY_MOUSE_SHAPE_N_RESIZE: cursor = .resizeUp
        case GHOSTTY_MOUSE_SHAPE_S_RESIZE: cursor = .resizeDown
        case GHOSTTY_MOUSE_SHAPE_NS_RESIZE: cursor = .resizeUpDown
        case GHOSTTY_MOUSE_SHAPE_EW_RESIZE: cursor = .resizeLeftRight
        case GHOSTTY_MOUSE_SHAPE_VERTICAL_TEXT: cursor = .iBeamCursorForVerticalLayout
        case GHOSTTY_MOUSE_SHAPE_CONTEXT_MENU: cursor = .contextualMenu
        case GHOSTTY_MOUSE_SHAPE_CROSSHAIR: cursor = .crosshair
        case GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED: cursor = .operationNotAllowed
        default: return
        }
        window?.invalidateCursorRects(for: self)
    }

    // MARK: Local events

    private func handleLocalEvent(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .keyUp: return localEventKeyUp(event)
        case .leftMouseDown: return localEventLeftMouseDown(event)
        case .leftMouseUp: return localEventLeftMouseUp(event)
        default: return event
        }
    }

    /// Hit-tested from the top of the window, so a view drawn over the
    /// terminal, such as the command palette, keeps its clicks.
    private func isUnderMouse(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, let content = window.contentView else { return false }
        return content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow) === self
    }

    private func localEventLeftMouseDown(_ event: NSEvent) -> NSEvent? {
        guard isUnderMouse(event), let window, window.firstResponder !== self else { return event }

        // The click only moves focus between surfaces, so the shell must not see it.
        if NSApp.isActive && window.isKeyWindow {
            window.makeFirstResponder(self)
            return nil
        }

        // The window itself is not key yet. AppKit still needs the event to
        // activate it, so it is passed on.
        window.makeFirstResponder(self)
        return event
    }

    /// Releases are matched to presses here rather than in mouseUp, because
    /// AppKit can deliver the release elsewhere when focus changed mid-click,
    /// and a press without a release leaves the terminal dragging a selection.
    private func localEventLeftMouseUp(_ event: NSEvent) -> NSEvent? {
        guard leftButtonPressed, let surface else { return event }
        leftButtonPressed = false
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, Ghostty.ghosttyMods(event.modifierFlags))
        ghostty_surface_mouse_pressure(surface, 0, 0)
        return event
    }

    private func localEventKeyUp(_ event: NSEvent) -> NSEvent? {
        guard event.modifierFlags.contains(.command), focused else { return event }
        keyUp(with: event)
        return nil
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        guard let surface else { return }
        if window?.firstResponder !== self {
            window?.makeFirstResponder(self)
        }
        leftButtonPressed = true
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, Ghostty.ghosttyMods(event.modifierFlags))
    }

    override func mouseUp(with event: NSEvent) {
        // Handled by the local event monitor.
    }

    override func otherMouseDown(with event: NSEvent) {
        guard let surface else { return }
        let button = Ghostty.mouseButton(fromNSEventButtonNumber: event.buttonNumber)
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, button, Ghostty.ghosttyMods(event.modifierFlags))
    }

    override func otherMouseUp(with event: NSEvent) {
        guard let surface else { return }
        let button = Ghostty.mouseButton(fromNSEventButtonNumber: event.buttonNumber)
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, button, Ghostty.ghosttyMods(event.modifierFlags))
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let surface,
            ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, Ghostty.ghosttyMods(event.modifierFlags))
        else { return super.rightMouseDown(with: event) }
    }

    override func rightMouseUp(with event: NSEvent) {
        guard let surface,
            ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, Ghostty.ghosttyMods(event.modifierFlags))
        else { return super.rightMouseUp(with: event) }
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        sendMousePosition(event)
    }

    override func mouseExited(with event: NSEvent) {
        // While dragging, drag events keep reporting the position past the edge.
        guard let surface, NSEvent.pressedMouseButtons == 0 else { return }
        ghostty_surface_mouse_pos(surface, -1, -1, Ghostty.ghosttyMods(event.modifierFlags))
    }

    override func mouseMoved(with event: NSEvent) {
        sendMousePosition(event)
        linkPreview.avoid(convert(event.locationInWindow, from: nil))
    }

    override func mouseDragged(with event: NSEvent) {
        sendMousePosition(event)
    }

    override func rightMouseDragged(with event: NSEvent) {
        sendMousePosition(event)
    }

    override func otherMouseDragged(with event: NSEvent) {
        sendMousePosition(event)
    }

    private func sendMousePosition(_ event: NSEvent) {
        guard let surface else { return }
        let pos = convert(event.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(surface, pos.x, frame.height - pos.y, Ghostty.ghosttyMods(event.modifierFlags))
    }

    override func scrollWheel(with event: NSEvent) {
        guard let surface else { return }
        var x = event.scrollingDeltaX
        var y = event.scrollingDeltaY
        let precision = event.hasPreciseScrollingDeltas
        if precision {
            x *= 2
            y *= 2
        }
        let mods = Ghostty.scrollMods(precision: precision, momentum: Ghostty.momentum(event.momentumPhase))
        ghostty_surface_mouse_scroll(surface, x, y, mods)
    }

    override func pressureChange(with event: NSEvent) {
        guard let surface else { return }
        ghostty_surface_mouse_pressure(surface, UInt32(event.stage), Double(event.pressure))
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard event.type == .rightMouseDown else { return nil }
        let menu = NSMenu()
        if let surface, ghostty_surface_has_selection(surface) {
            menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        }
        menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
        return menu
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

    // MARK: Search

    /// Opens the find bar, or refocuses it when already open. A needle comes
    /// with `search_selection` and replaces whatever was typed.
    func startSearch(needle: String?) {
        let bar = searchBar ?? makeSearchBar()
        if let needle, !needle.isEmpty {
            bar.needle = needle
        }
        bar.focusField()
    }

    func endSearch() {
        guard let bar = searchBar else { return }
        searchDebounce?.invalidate()
        searchBar = nil
        let barHadFocus = (window?.firstResponder as? NSView)?.isDescendant(of: bar) == true
        bar.removeFromSuperview()
        if barHadFocus { window?.makeFirstResponder(self) }
    }

    // MARK: Dropping

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        insertDropped(from: sender.draggingPasteboard)
    }

    func insertDropped(from pasteboard: NSPasteboard) -> Bool {
        guard
            let text = DropText.text(
                url: pasteboard.string(forType: .URL),
                fileURLs: pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [],
                string: pasteboard.string(forType: .string))
        else { return false }
        insertText(text, replacementRange: NSRange(location: 0, length: 0))
        return true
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

    func setSearchTotal(_ total: Int?) {
        searchBar?.total = total
    }

    func setSearchSelected(_ selected: Int?) {
        searchBar?.selected = selected
    }

    private func makeSearchBar() -> SearchBarView {
        let bar = SearchBarView()
        bar.onChange = { [weak self] needle in self?.searchChanged(needle) }
        bar.onNext = { [weak self] in self?.perform(action: "navigate_search:next") }
        bar.onPrevious = { [weak self] in self?.perform(action: "navigate_search:previous") }
        bar.onClose = { [weak self] in self?.perform(action: "end_search") }
        bar.onReturnToTerminal = { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self)
        }
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
        searchBar = bar
        return bar
    }

    /// Very short needles match nearly everything, so they wait for a pause in
    /// typing before searching the whole scrollback.
    private func searchChanged(_ needle: String) {
        searchDebounce?.invalidate()
        let search = { [weak self] in _ = self?.perform(action: "search:\(needle)") }
        if needle.isEmpty || needle.count >= 3 {
            search()
        } else {
            searchDebounce = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { _ in search() }
        }
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        guard let surface else {
            interpretKeyEvents([event])
            return
        }

        // Ghostty may want different modifiers for text translation (option-as-alt).
        let translationModsGhostty = Ghostty.eventModifierFlags(
            mods: ghostty_surface_key_translation_mods(surface, Ghostty.ghosttyMods(event.modifierFlags)))
        var translationMods = event.modifierFlags
        for flag in [NSEvent.ModifierFlags.shift, .control, .option, .command] {
            if translationModsGhostty.contains(flag) {
                translationMods.insert(flag)
            } else {
                translationMods.remove(flag)
            }
        }

        // The original event object must be reused when nothing changed, or
        // Korean input breaks. AppKit appears to compare event identity somewhere.
        let translationEvent: NSEvent
        if translationMods == event.modifierFlags {
            translationEvent = event
        } else {
            translationEvent =
                NSEvent.keyEvent(
                    with: event.type,
                    location: event.locationInWindow,
                    modifierFlags: translationMods,
                    timestamp: event.timestamp,
                    windowNumber: event.windowNumber,
                    context: nil,
                    characters: event.characters(byApplyingModifiers: translationMods) ?? "",
                    charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
                    isARepeat: event.isARepeat,
                    keyCode: event.keyCode) ?? event
        }

        let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS

        // interpretKeyEvents drives the input method. insertText collects into
        // the accumulator while it is non-nil, so composed text is sent once.
        keyTextAccumulator = []
        defer { keyTextAccumulator = nil }

        let markedTextBefore = markedText.length > 0
        let keyboardIdBefore: String? = markedTextBefore ? nil : KeyboardLayout.id

        lastPerformKeyEvent = nil
        interpretKeyEvents([translationEvent])

        // A keyboard layout switch was consumed by the input method.
        if !markedTextBefore && keyboardIdBefore != KeyboardLayout.id {
            return
        }

        syncPreedit(clearIfNeeded: markedTextBefore)

        if let texts = keyTextAccumulator, !texts.isEmpty {
            for text in texts {
                _ = keyAction(action, event: event, translationEvent: translationEvent, text: text)
            }
        } else {
            // Still composing if preedit is showing, or if this key just cleared
            // it (e.g. backspace during Japanese input cancels but must not delete).
            _ = keyAction(
                action,
                event: event,
                translationEvent: translationEvent,
                text: translationEvent.ghosttyCharacters,
                composing: markedText.length > 0 || markedTextBefore)
        }
    }

    override func keyUp(with event: NSEvent) {
        _ = keyAction(GHOSTTY_ACTION_RELEASE, event: event)
    }

    /// Command-key combinations arrive here before keyDown. Bindings are handled
    /// directly. Other command/control events are let through the responder chain
    /// once, and if they come back via doCommand they are sent to keyDown so
    /// Ghostty can encode them for the shell.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, focused, let surface else { return false }

        var flags = ghostty_binding_flags_e(0)
        var keyEvent = event.ghosttyKeyEvent(GHOSTTY_ACTION_PRESS)
        let isBinding = (event.characters ?? "").withCString { ptr -> Bool in
            keyEvent.text = ptr
            return ghostty_surface_key_is_binding(surface, keyEvent, &flags)
        }
        if isBinding {
            keyDown(with: event)
            return true
        }

        let equivalent: String
        switch event.charactersIgnoringModifiers {
        case "\r":
            guard event.modifierFlags.contains(.control) else { return false }
            equivalent = "\r"

        case "/":
            // Control-/ beeps in AppKit, so it is treated as control-_.
            guard event.modifierFlags.contains(.control),
                event.modifierFlags.isDisjoint(with: [.shift, .command, .option])
            else { return false }
            equivalent = "_"

        default:
            // Synthetic events (e.g. the escape AppKit makes from cmd+.) have a zero timestamp.
            if event.timestamp == 0 { return false }

            if !event.modifierFlags.contains(.command) && !event.modifierFlags.contains(.control) {
                lastPerformKeyEvent = nil
                return false
            }

            if let lastPerformKeyEvent {
                self.lastPerformKeyEvent = nil
                if lastPerformKeyEvent == event.timestamp {
                    equivalent = event.characters ?? ""
                    break
                }
            }

            lastPerformKeyEvent = event.timestamp
            return false
        }

        let finalEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: event.locationInWindow,
            modifierFlags: event.modifierFlags,
            timestamp: event.timestamp,
            windowNumber: event.windowNumber,
            context: nil,
            characters: equivalent,
            charactersIgnoringModifiers: equivalent,
            isARepeat: event.isARepeat,
            keyCode: event.keyCode)
        keyDown(with: finalEvent!)
        return true
    }

    override func flagsChanged(with event: NSEvent) {
        let mod: UInt32
        switch event.keyCode {
        case 0x39: mod = GHOSTTY_MODS_CAPS.rawValue
        case 0x38, 0x3C: mod = GHOSTTY_MODS_SHIFT.rawValue
        case 0x3B, 0x3E: mod = GHOSTTY_MODS_CTRL.rawValue
        case 0x3A, 0x3D: mod = GHOSTTY_MODS_ALT.rawValue
        case 0x37, 0x36: mod = GHOSTTY_MODS_SUPER.rawValue
        default: return
        }

        if hasMarkedText() { return }

        let mods = Ghostty.ghosttyMods(event.modifierFlags)
        var action = GHOSTTY_ACTION_RELEASE
        if mods.rawValue & mod != 0 {
            // With the modifier held, this is a press only if the side that
            // changed is the side still down.
            let sidePressed: Bool
            switch event.keyCode {
            case 0x3C: sidePressed = event.modifierFlags.rawValue & UInt(NX_DEVICERSHIFTKEYMASK) != 0
            case 0x3E: sidePressed = event.modifierFlags.rawValue & UInt(NX_DEVICERCTLKEYMASK) != 0
            case 0x3D: sidePressed = event.modifierFlags.rawValue & UInt(NX_DEVICERALTKEYMASK) != 0
            case 0x36: sidePressed = event.modifierFlags.rawValue & UInt(NX_DEVICERCMDKEYMASK) != 0
            default: sidePressed = true
            }
            if sidePressed { action = GHOSTTY_ACTION_PRESS }
        }

        _ = keyAction(action, event: event)
    }

    private func keyAction(
        _ action: ghostty_input_action_e,
        event: NSEvent,
        translationEvent: NSEvent? = nil,
        text: String? = nil,
        composing: Bool = false
    ) -> Bool {
        guard let surface else { return false }

        var keyEvent = event.ghosttyKeyEvent(action, translationMods: translationEvent?.modifierFlags)
        keyEvent.composing = composing

        // Control characters are encoded by Ghostty itself, so only printable text is passed.
        if let text, let first = text.utf8.first, first >= 0x20 {
            return text.withCString { ptr in
                keyEvent.text = ptr
                return ghostty_surface_key(surface, keyEvent)
            }
        }
        return ghostty_surface_key(surface, keyEvent)
    }

    // MARK: Clipboard callbacks

    func readClipboard(
        _ location: ghostty_clipboard_e,
        state: UnsafeMutableRawPointer?,
        mimes: UnsafePointer<UnsafePointer<CChar>?>?,
        mimeCount: Int,
        list: Bool
    ) -> ghostty_clipboard_read_result_e {
        guard let surface, let pasteboard = NSPasteboard.ghostty(location) else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
        var seen = Set<String>()
        let contents = (0..<mimeCount)
            .compactMap { mimes?[$0].map { String(cString: $0) } }
            .filter { seen.insert($0).inserted }
            .compactMap { mime in pasteboard.ghosttyData(forMime: mime).map { ClipboardContent(mime: mime, data: $0) } }
        guard !contents.isEmpty || list else { return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE }
        let available = list ? pasteboard.ghosttyAvailableMimes() : []
        ClipboardContent.complete(surface, state: state, contents: contents, available: available)
        return GHOSTTY_CLIPBOARD_READ_STARTED
    }

    func confirmReadClipboard(
        _ confirm: UnsafePointer<ghostty_clipboard_confirm_s>?,
        state: UnsafeMutableRawPointer?,
        request: ghostty_clipboard_request_e
    ) {
        guard let surface else { return }
        guard let confirm = confirm?.pointee else { return ghostty_surface_deny_clipboard_request(surface, state) }
        let contents = ClipboardContent.copy(confirm.contents, count: confirm.contents_len)
        let available = (0..<confirm.available_len).compactMap { confirm.available?[$0].map { String(cString: $0) } }
        let kind: ClipboardConfirmation.Request =
            switch request {
            case GHOSTTY_CLIPBOARD_REQUEST_PASTE: .paste
            case GHOSTTY_CLIPBOARD_REQUEST_OSC_52_WRITE, GHOSTTY_CLIPBOARD_REQUEST_KITTY_WRITE: .write
            default: .read
            }
        if let state { pendingClipboardRequests.insert(state) }
        ClipboardConfirmation.ask(kind, contents: ClipboardContent.summary(contents), in: window) { [weak self] allowed in
            guard let self, let surface = self.surface else { return }
            if let state, self.pendingClipboardRequests.remove(state) == nil { return }
            if allowed {
                ClipboardContent.complete(surface, state: state, contents: contents, available: available, confirmed: true)
            } else {
                ghostty_surface_deny_clipboard_request(surface, state)
            }
        }
    }

    func writeClipboard(_ location: ghostty_clipboard_e, content: UnsafePointer<ghostty_clipboard_content_s>?, count: Int, confirm: Bool) {
        guard let pasteboard = NSPasteboard.ghostty(location) else { return }
        let contents = ClipboardContent.copy(content, count: count)
        let items = contents.compactMap { item in
            NSPasteboard.PasteboardType(mimeType: item.mime).map { ($0, item.data) }
        }
        guard !items.isEmpty else { return }

        let write = {
            pasteboard.declareTypes(items.map(\.0), owner: nil)
            for (type, data) in items {
                pasteboard.setData(data, forType: type)
            }
        }
        guard confirm else { return write() }
        ClipboardConfirmation.ask(.write, contents: ClipboardContent.summary(contents), in: window) { allowed in
            if allowed { write() }
        }
    }
}

// MARK: - NSTextInputTraits

/// A terminal is not prose. Without these, macOS treats it as any other text
/// field and offers its typing help there: completions and predictions,
/// which include codes from Messages, corrections and Writing Tools. The
/// setters are part of the protocol; nothing may turn the help back on.
extension TerminalSurfaceView: NSTextInputTraits {
    var autocorrectionType: NSTextInputTraitType {
        get { .no }
        set {}
    }
    var spellCheckingType: NSTextInputTraitType {
        get { .no }
        set {}
    }
    var grammarCheckingType: NSTextInputTraitType {
        get { .no }
        set {}
    }
    var smartQuotesType: NSTextInputTraitType {
        get { .no }
        set {}
    }
    var smartDashesType: NSTextInputTraitType {
        get { .no }
        set {}
    }
    var smartInsertDeleteType: NSTextInputTraitType {
        get { .no }
        set {}
    }
    var textReplacementType: NSTextInputTraitType {
        get { .no }
        set {}
    }
    var textCompletionType: NSTextInputTraitType {
        get { .no }
        set {}
    }
    var inlinePredictionType: NSTextInputTraitType {
        get { .no }
        set {}
    }
    var mathExpressionCompletionType: NSTextInputTraitType {
        get { .no }
        set {}
    }
    var writingToolsBehavior: NSWritingToolsBehavior {
        get { .none }
        set {}
    }
}

// MARK: - NSTextInputClient

extension TerminalSurfaceView: NSTextInputClient {
    func hasMarkedText() -> Bool {
        markedText.length > 0
    }

    func markedRange() -> NSRange {
        guard markedText.length > 0 else { return NSRange() }
        return NSRange(location: 0, length: markedText.length)
    }

    func selectedRange() -> NSRange {
        guard let surface else { return NSRange() }
        var text = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &text) else { return NSRange() }
        defer { ghostty_surface_free_text(surface, &text) }
        return NSRange(location: Int(text.offset_start), length: Int(text.offset_len))
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        switch string {
        case let attributed as NSAttributedString:
            markedText = NSMutableAttributedString(attributedString: attributed)
        case let plain as String:
            markedText = NSMutableAttributedString(string: plain)
        default:
            return
        }

        // Outside of keyDown (e.g. a layout switch while composing) the preedit
        // must be pushed right away.
        if keyTextAccumulator == nil {
            syncPreedit()
        }
    }

    func unmarkText() {
        guard markedText.length > 0 else { return }
        markedText.mutableString.setString("")
        syncPreedit()
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        []
    }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard let surface, range.length > 0 else { return nil }
        var text = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        return NSAttributedString(string: String(cString: text.text))
    }

    func characterIndex(for point: NSPoint) -> Int {
        0
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface else { return NSRect(origin: frame.origin, size: .zero) }

        var x: Double = 0
        var y: Double = 0
        var width: Double = cellSize.width
        var height: Double = cellSize.height
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)

        // Dictation's microphone indicator needs a zero-width rect at the cursor.
        if range.length == 0, width > 0 {
            width = 0
            x += cellSize.width * Double(range.location + range.length)
        }

        let viewRect = NSRect(x: x, y: frame.height - y, width: width, height: max(height, cellSize.height))
        let windowRect = convert(viewRect, to: nil)
        guard let window else { return windowRect }
        return window.convertToScreen(windowRect)
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        guard NSApp.currentEvent != nil, let surface else { return }

        let chars: String
        switch string {
        case let attributed as NSAttributedString: chars = attributed.string
        case let plain as String: chars = plain
        default: return
        }

        unmarkText()

        if keyTextAccumulator != nil {
            keyTextAccumulator?.append(chars)
            return
        }

        chars.withCString { ghostty_surface_text(surface, $0, UInt(chars.utf8.count)) }
    }

    /// Exists to avoid the beep for unhandled selectors and to send back
    /// command-key events that performKeyEquivalent deferred.
    override func doCommand(by selector: Selector) {
        if let lastPerformKeyEvent, let current = NSApp.currentEvent, lastPerformKeyEvent == current.timestamp {
            NSApp.sendEvent(current)
            return
        }

        switch selector {
        case #selector(moveToBeginningOfDocument(_:)): perform(action: "scroll_to_top")
        case #selector(moveToEndOfDocument(_:)): perform(action: "scroll_to_bottom")
        default: break
        }
    }

    private func syncPreedit(clearIfNeeded: Bool = true) {
        guard let surface else { return }
        if markedText.length > 0 {
            let string = markedText.string
            string.withCString { ghostty_surface_preedit(surface, $0, UInt(string.utf8.count)) }
        } else if clearIfNeeded {
            ghostty_surface_preedit(surface, nil, 0)
        }
    }
}

/// A view that never takes mouse events, so overlays don't block the terminal.
final class PassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
