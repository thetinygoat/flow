import AppKit
import UniformTypeIdentifiers
import GhosttyKit

/// The host-side decisions libghostty delegates to the app: anything that is
/// about windows, tabs, or splits rather than a single terminal surface.
@MainActor
protocol GhosttyRuntimeDelegate: AnyObject {
    func runtimeWantsNewWorkspace(_ runtime: GhosttyRuntime)
    func runtime(_ runtime: GhosttyRuntime, wantsNewTabFrom surface: TerminalSurfaceView?)
    func runtime(_ runtime: GhosttyRuntime, wantsSplit direction: SplitDirection, from surface: TerminalSurfaceView) -> Bool
    func runtime(_ runtime: GhosttyRuntime, wantsClose surface: TerminalSurfaceView)
    func runtime(_ runtime: GhosttyRuntime, wantsCloseTabs mode: TabCloseMode, from surface: TerminalSurfaceView)
    func runtime(_ runtime: GhosttyRuntime, wantsCloseWindowFrom surface: TerminalSurfaceView)
    func runtime(_ runtime: GhosttyRuntime, wantsGotoTab target: ghostty_action_goto_tab_e)
    func runtime(_ runtime: GhosttyRuntime, wantsGotoSplit direction: PaneNavigation, from surface: TerminalSurfaceView)
    func runtime(_ runtime: GhosttyRuntime, wantsResizeSplit direction: ResizeDirection, amount: Int, from surface: TerminalSurfaceView)
    func runtime(_ runtime: GhosttyRuntime, wantsEqualizeSplitsFrom surface: TerminalSurfaceView)
    func runtime(_ runtime: GhosttyRuntime, wantsToggleZoomFrom surface: TerminalSurfaceView)
    func runtime(_ runtime: GhosttyRuntime, wantsSecureKeyboardEntry enabled: Bool)
    func runtimeWantsOpenConfig(_ runtime: GhosttyRuntime)
    func runtimeWantsReloadConfig(_ runtime: GhosttyRuntime)
    func runtimeDidChangeColorScheme(_ runtime: GhosttyRuntime)
    func runtime(_ runtime: GhosttyRuntime, wantsCommandPaletteFrom surface: TerminalSurfaceView)
    func runtime(_ runtime: GhosttyRuntime, wantsNotification title: String, body: String, from surface: TerminalSurfaceView)
    func runtime(_ runtime: GhosttyRuntime, didFinish command: CommandFinish, in surface: TerminalSurfaceView)
    /// The program in the terminal took down the progress it was reporting.
    func runtime(_ runtime: GhosttyRuntime, didRemoveProgressIn surface: TerminalSurfaceView)
}

/// Owns the single `ghostty_app_t` and receives its callbacks. Every libghostty
/// call must happen on the main thread. libghostty calls back on the main
/// thread, except `wakeup_cb`, which hops there before ticking. The C
/// callbacks can't carry Swift's isolation, so they assume the main actor,
/// as do the observers registered on the main queue.
@MainActor
final class GhosttyRuntime {
    weak var delegate: GhosttyRuntimeDelegate?
    var onConfigChange: (() -> Void)?
    private(set) var config: GhosttyConfig
    /// Loaded and reloaded with the config, from the same file.
    private(set) var options: FlowOptions
    let app: ghostty_app_t
    /// What libghostty holds as its userdata. It outlives a queued wakeup,
    /// which may arrive after the runtime has gone.
    private let handle: Handle
    private let surfaces = NSHashTable<TerminalSurfaceView>.weakObjects()
    private var observers: [NSObjectProtocol] = []
    private var appearanceObserver: NSKeyValueObservation?
    private(set) var colorScheme = GHOSTTY_COLOR_SCHEME_LIGHT
    let configFile: URL

    init(configFile: URL = ConfigFile.url) throws {
        self.configFile = configFile
        let text = ConfigFile.read(configFile)
        config = try GhosttyConfig(file: configFile, text: text)
        options = FlowOptions(file: configFile, text: text)

        let handle = Handle()
        self.handle = handle
        var runtimeConfig = ghostty_runtime_config_s(
            userdata: Unmanaged.passUnretained(handle).toOpaque(),
            supports_selection_clipboard: true,
            wakeup_cb: { userdata in
                let handle = Unmanaged<Handle>.fromOpaque(userdata!).takeUnretainedValue()
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let runtime = handle.runtime else { return }
                        ghostty_app_tick(runtime.app)
                    }
                }
            },
            action_cb: { app, target, action in
                MainActor.assumeIsolated { GhosttyRuntime.dispatch(app: app!, target: target, action: action) }
            },
            read_clipboard_cb: { userdata, location, state, mimes, mimeCount, list in
                MainActor.assumeIsolated {
                    TerminalSurfaceView.from(userdata: userdata).readClipboard(
                        location, state: state, mimes: mimes, mimeCount: mimeCount, list: list)
                }
            },
            confirm_read_clipboard_cb: { userdata, confirm, state, request in
                MainActor.assumeIsolated {
                    TerminalSurfaceView.from(userdata: userdata).confirmReadClipboard(confirm, state: state, request: request)
                }
            },
            write_clipboard_cb: { userdata, location, content, count, confirm in
                MainActor.assumeIsolated {
                    TerminalSurfaceView.from(userdata: userdata).writeClipboard(location, content: content, count: count, confirm: confirm)
                }
            },
            close_surface_cb: { userdata, _ in
                MainActor.assumeIsolated {
                    let surface = TerminalSurfaceView.from(userdata: userdata)
                    surface.runtime.delegate?.runtime(surface.runtime, wantsClose: surface)
                }
            })

        guard let app = ghostty_app_new(&runtimeConfig, config.cValue) else {
            throw GhosttyError.apiFailed
        }
        self.app = app
        handle.runtime = self
        ghostty_app_set_focus(app, NSApp.isActive)

        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSTextInputContext.keyboardSelectionDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    ghostty_app_keyboard_changed(self.app)
                }
            },
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    ghostty_app_set_focus(self.app, true)
                }
            },
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    ghostty_app_set_focus(self.app, false)
                }
            },
        ]
        // libghostty resolves `theme = light:…,dark:…` from the scheme it is told.
        appearanceObserver = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self] app, _ in
            MainActor.assumeIsolated {
                self?.setColorScheme(
                    app.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                        ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT)
            }
        }
    }

    var isDark: Bool { colorScheme == GHOSTTY_COLOR_SCHEME_DARK }

    private func setColorScheme(_ scheme: ghostty_color_scheme_e) {
        colorScheme = scheme
        delegate?.runtimeDidChangeColorScheme(self)
        ghostty_app_set_color_scheme(app, scheme)
        for surface in surfaces.allObjects {
            surface.setColorScheme(scheme)
        }
    }

    /// Started terminals hold their runtime, so by now none is left to free
    /// its surface into a freed app.
    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        let outlived = !surfaces.allObjects.isEmpty
        assert(!outlived, "a terminal outlived its runtime")
        ghostty_app_free(app)
    }

    var needsConfirmQuit: Bool {
        ghostty_app_needs_confirm_quit(app)
    }

    func register(_ surface: TerminalSurfaceView) {
        surfaces.add(surface)
    }

    /// libghostty passes the new config on to every terminal and then reports
    /// it back as a config change, which is when the windows take it up.
    /// Updating the terminals again here would give each one the config twice.
    /// The file is read once, so libghostty's config and Flow's options
    /// can't disagree.
    func reloadConfig() {
        let text = ConfigFile.read(configFile)
        guard let newConfig = try? GhosttyConfig(file: configFile, text: text) else { return }
        config = newConfig
        options = FlowOptions(file: configFile, text: text)
        for surface in surfaces.allObjects {
            surface.configDidChange(newConfig)
        }
        ghostty_app_update_config(app, newConfig.cValue)
    }

    // MARK: Actions

    private static func dispatch(app: ghostty_app_t, target: ghostty_target_s, action: ghostty_action_s) -> Bool {
        guard let runtime = Unmanaged<Handle>.fromOpaque(ghostty_app_userdata(app)!).takeUnretainedValue().runtime else { return false }
        let surface: TerminalSurfaceView? =
            target.tag == GHOSTTY_TARGET_SURFACE
            ? TerminalSurfaceView.from(surface: target.target.surface)
            : nil
        return runtime.handle(action, surface: surface)
    }

    private func handle(_ action: ghostty_action_s, surface: TerminalSurfaceView?) -> Bool {
        switch action.tag {
        case GHOSTTY_ACTION_QUIT:
            NSApp.terminate(nil)

        case GHOSTTY_ACTION_NEW_WINDOW:
            delegate?.runtimeWantsNewWorkspace(self)

        case GHOSTTY_ACTION_NEW_TAB:
            delegate?.runtime(self, wantsNewTabFrom: surface)

        case GHOSTTY_ACTION_NEW_SPLIT:
            guard let surface, let delegate else { return false }
            return delegate.runtime(self, wantsSplit: SplitDirection(action.action.new_split), from: surface)

        case GHOSTTY_ACTION_CLOSE_TAB:
            guard let surface else { return false }
            let mode: TabCloseMode =
                switch action.action.close_tab_mode {
                case GHOSTTY_ACTION_CLOSE_TAB_MODE_OTHER: .others
                case GHOSTTY_ACTION_CLOSE_TAB_MODE_RIGHT: .right
                default: .this
                }
            delegate?.runtime(self, wantsCloseTabs: mode, from: surface)

        case GHOSTTY_ACTION_CLOSE_WINDOW:
            guard let surface else { return false }
            delegate?.runtime(self, wantsCloseWindowFrom: surface)

        case GHOSTTY_ACTION_GOTO_TAB:
            delegate?.runtime(self, wantsGotoTab: action.action.goto_tab)

        case GHOSTTY_ACTION_GOTO_SPLIT:
            guard let surface else { return false }
            delegate?.runtime(self, wantsGotoSplit: PaneNavigation(action.action.goto_split), from: surface)

        case GHOSTTY_ACTION_RESIZE_SPLIT:
            guard let surface else { return false }
            let resize = action.action.resize_split
            delegate?.runtime(self, wantsResizeSplit: ResizeDirection(resize.direction), amount: Int(resize.amount), from: surface)

        case GHOSTTY_ACTION_TOGGLE_SPLIT_ZOOM:
            guard let surface else { return false }
            delegate?.runtime(self, wantsToggleZoomFrom: surface)

        case GHOSTTY_ACTION_EQUALIZE_SPLITS:
            guard let surface else { return false }
            delegate?.runtime(self, wantsEqualizeSplitsFrom: surface)

        case GHOSTTY_ACTION_SET_TITLE:
            guard let surface else { return false }
            surface.setTitle(action.action.set_title.title.map { String(cString: $0) } ?? "")

        case GHOSTTY_ACTION_PWD:
            guard let surface else { return false }
            surface.pwd = action.action.pwd.pwd.map { String(cString: $0) }

        case GHOSTTY_ACTION_CELL_SIZE:
            guard let surface else { return false }
            surface.cellSizeInPixels = NSSize(
                width: Int(action.action.cell_size.width),
                height: Int(action.action.cell_size.height))

        case GHOSTTY_ACTION_DESKTOP_NOTIFICATION:
            guard let surface else { return false }
            let notification = action.action.desktop_notification
            delegate?.runtime(
                self,
                wantsNotification: notification.title.map { String(cString: $0) } ?? "",
                body: notification.body.map { String(cString: $0) } ?? "",
                from: surface)

        case GHOSTTY_ACTION_COMMAND_FINISHED:
            guard let surface else { return false }
            let finished = action.action.command_finished
            delegate?.runtime(
                self,
                didFinish: CommandFinish(
                    exitCode: finished.exit_code < 0 ? nil : Int(finished.exit_code),
                    duration: .nanoseconds(Int64(clamping: finished.duration))),
                in: surface)

        case GHOSTTY_ACTION_MOUSE_OVER_LINK:
            guard let surface else { return false }
            let link = action.action.mouse_over_link
            let url = link.url.flatMap { String(data: Data(bytes: $0, count: Int(link.len)), encoding: .utf8) }
            surface.setHoveredLink(url?.isEmpty == false ? url : nil)

        case GHOSTTY_ACTION_SCROLLBAR:
            guard let surface else { return false }
            let scrollbar = action.action.scrollbar
            surface.setScrollbar(total: Int(scrollbar.total), offset: Int(scrollbar.offset), visibleRows: Int(scrollbar.len))

        case GHOSTTY_ACTION_MOUSE_SHAPE:
            guard let surface else { return false }
            surface.setMouseShape(action.action.mouse_shape)

        case GHOSTTY_ACTION_MOUSE_VISIBILITY:
            NSCursor.setHiddenUntilMouseMoves(action.action.mouse_visibility == GHOSTTY_MOUSE_HIDDEN)

        case GHOSTTY_ACTION_RING_BELL:
            NSSound.beep()

        case GHOSTTY_ACTION_OPEN_URL:
            let openURL = action.action.open_url
            guard let bytes = openURL.url,
                let string = String(data: Data(bytes: bytes, count: Int(openURL.len)), encoding: .utf8)
            else { return false }
            switch openURL.kind {
            // Only these come from Ghostty itself; any program can print the others.
            case GHOSTTY_ACTION_OPEN_URL_KIND_TEXT, GHOSTTY_ACTION_OPEN_URL_KIND_HTML:
                guard let url = LinkTarget.url(for: string, relativeTo: surface?.workingDirectory) else { return false }
                if openURL.kind == GHOSTTY_ACTION_OPEN_URL_KIND_TEXT {
                    NSWorkspace.shared.openAsPlainText(url)
                } else {
                    NSWorkspace.shared.open(url)
                }
            // Handled even when blocked, since otherwise Ghostty opens the link itself.
            case GHOSTTY_ACTION_OPEN_URL_KIND_OSC8:
                UntrustedLinkAlert.open(UntrustedLink(string), in: surface?.window)
            default:
                UntrustedLinkAlert.open(.matched(string, relativeTo: surface?.workingDirectory), in: surface?.window)
            }

        // A soft reload, sent when the light or dark theme takes effect, wants
        // the config already loaded back, which libghostty resolves for the
        // new theme. It comes before the delegate is set at launch too. Each
        // terminal sends its own, for itself alone.
        case GHOSTTY_ACTION_RELOAD_CONFIG:
            if action.action.reload_config.soft {
                withExtendedLifetime(config) { config in
                    if let surface {
                        surface.surface.map { ghostty_surface_update_config($0, config.cValue) }
                    } else {
                        ghostty_app_update_config(app, config.cValue)
                    }
                }
            } else {
                delegate?.runtimeWantsReloadConfig(self)
            }

        case GHOSTTY_ACTION_OPEN_CONFIG:
            delegate?.runtimeWantsOpenConfig(self)

        case GHOSTTY_ACTION_SECURE_INPUT:
            let mode = action.action.secure_input
            if let surface {
                guard config.autoSecureInput else { return false }
                surface.passwordInput = mode.applied(to: surface.passwordInput)
            } else {
                delegate?.runtime(self, wantsSecureKeyboardEntry: mode.applied(to: SecureInput.shared.global))
            }

        // Search actions can arrive while a key event is still being handled,
        // so focus changes wait for the next turn of the run loop.
        case GHOSTTY_ACTION_START_SEARCH:
            guard let surface else { return false }
            let needle = action.action.start_search.needle.map { String(cString: $0) }
            DispatchQueue.main.async { surface.startSearch(needle: needle) }

        case GHOSTTY_ACTION_END_SEARCH:
            guard let surface else { return false }
            DispatchQueue.main.async { surface.endSearch() }

        case GHOSTTY_ACTION_TOGGLE_COMMAND_PALETTE:
            guard let surface else { return false }
            DispatchQueue.main.async { self.delegate?.runtime(self, wantsCommandPaletteFrom: surface) }

        case GHOSTTY_ACTION_SEARCH_TOTAL:
            guard let surface else { return false }
            let total = action.action.search_total.total
            surface.setSearchTotal(total >= 0 ? Int(total) : nil)

        case GHOSTTY_ACTION_SEARCH_SELECTED:
            guard let surface else { return false }
            let selected = action.action.search_selected.selected
            surface.setSearchSelected(selected >= 0 ? Int(selected) : nil)

        case GHOSTTY_ACTION_TOGGLE_FULLSCREEN:
            guard let window = surface?.window else { return false }
            window.toggleFullScreen(nil)

        case GHOSTTY_ACTION_TOGGLE_MAXIMIZE:
            guard let window = surface?.window else { return false }
            window.zoom(nil)

        // A new app config arrives after each reload and when the light or
        // dark theme takes effect; Flow's own window colors follow it.
        case GHOSTTY_ACTION_CONFIG_CHANGE where surface == nil:
            config = GhosttyConfig(copying: action.action.config_change.config, readFrom: config.copy)
            onConfigChange?()

        case GHOSTTY_ACTION_PROGRESS_REPORT:
            guard let surface else { return false }
            if action.action.progress_report.state == GHOSTTY_PROGRESS_STATE_REMOVE {
                delegate?.runtime(self, didRemoveProgressIn: surface)
            }

        case GHOSTTY_ACTION_CONFIG_CHANGE, GHOSTTY_ACTION_RENDERER_HEALTH, GHOSTTY_ACTION_COLOR_CHANGE:
            break

        default:
            logger.debug("unhandled action \(action.tag.rawValue)")
            return false
        }
        return true
    }
}

extension SplitDirection {
    init(_ c: ghostty_action_split_direction_e) {
        switch c {
        case GHOSTTY_SPLIT_DIRECTION_LEFT: self = .left
        case GHOSTTY_SPLIT_DIRECTION_DOWN: self = .down
        case GHOSTTY_SPLIT_DIRECTION_UP: self = .up
        default: self = .right
        }
    }
}

extension PaneNavigation {
    init(_ c: ghostty_action_goto_split_e) {
        switch c {
        case GHOSTTY_GOTO_SPLIT_PREVIOUS: self = .previous
        case GHOSTTY_GOTO_SPLIT_UP: self = .up
        case GHOSTTY_GOTO_SPLIT_LEFT: self = .left
        case GHOSTTY_GOTO_SPLIT_DOWN: self = .down
        case GHOSTTY_GOTO_SPLIT_RIGHT: self = .right
        default: self = .next
        }
    }
}

extension ResizeDirection {
    init(_ c: ghostty_action_resize_split_direction_e) {
        switch c {
        case GHOSTTY_RESIZE_SPLIT_UP: self = .up
        case GHOSTTY_RESIZE_SPLIT_DOWN: self = .down
        case GHOSTTY_RESIZE_SPLIT_LEFT: self = .left
        default: self = .right
        }
    }
}

extension ghostty_action_secure_input_e {
    func applied(to current: Bool) -> Bool {
        switch self {
        case GHOSTTY_SECURE_INPUT_ON: true
        case GHOSTTY_SECURE_INPUT_OFF: false
        default: !current
        }
    }
}

/// libghostty's reference to a runtime, which no longer leads anywhere once
/// the runtime has gone.
private final class Handle: @unchecked Sendable {
    weak var runtime: GhosttyRuntime?
}
