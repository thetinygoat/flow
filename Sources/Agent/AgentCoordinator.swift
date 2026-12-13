import Foundation

/// What the agent coordinator asks about Flow's terminals.
@MainActor
protocol AgentTerminalDirectory: AnyObject {
    func isOpen(_ terminal: UUID) -> Bool
    /// Every open terminal, in any window.
    func openTerminals() -> Set<UUID>
    func isInView(_ terminal: UUID) -> Bool
    /// The names an alert from an open terminal can go by.
    func names(of terminal: UUID) -> AgentCoordinator.TerminalNames?
    func reveal(_ terminal: UUID)
    /// What the agents in the terminal show has changed.
    func agentsDidChange(in terminal: UUID)
}

/// The agents in Flow's terminals: their sessions, the socket their hooks
/// report to, and the sounds and notifications they set off.
@MainActor
final class AgentCoordinator {
    struct TerminalNames {
        var workspace: String?
        var title: String
        var directory: String?
    }

    /// Where the hooks in each terminal report.
    let socket: URL
    private let sessions: AgentSessionStore
    private weak var terminals: AgentTerminalDirectory?
    private let options: () -> FlowOptions
    private let output: Output
    private var listener: AgentSocketListener?
    /// This Flow's shim directories, one per terminal.
    private let shims: String
    /// The open terminals as last seen, to tell which have closed.
    private var known: Set<UUID> = []
    /// The agents `flw launch` became, by pid, and the terminal each runs in.
    private var launched: [pid_t: (terminal: UUID, exit: DispatchSourceProcess)] = [:]

    /// Where alerts go: the desktop, or a test that can't make desktop
    /// notifications without an app bundle.
    private enum Output {
        case desktop(DesktopNotifications, AgentSounds)
        case recorder((AgentAlert, UUID) -> Void)
    }

    private var notifications: DesktopNotifications? {
        guard case .desktop(let notifications, _) = output else { return nil }
        return notifications
    }

    /// `present` takes the place of the sounds and desktop notifications,
    /// which are then never made.
    init(
        terminals: AgentTerminalDirectory, options: @escaping () -> FlowOptions, socket: URL = AgentEnvironment.socketURL(),
        shims: String = AgentShims.root(), present: ((AgentAlert, UUID) -> Void)? = nil
    ) {
        self.terminals = terminals
        self.options = options
        self.socket = socket
        self.shims = shims
        // Made now, so it is the notification center's delegate before a
        // click on one left from the last run arrives.
        output = present.map(Output.recorder) ?? .desktop(DesktopNotifications(), AgentSounds())
        sessions = AgentSessionStore(
            isLive: { [weak terminals] id in terminals?.isOpen(id) == true },
            isVisible: { [weak terminals] id in terminals?.isInView(id) == true })
        sessions.onChange = { [weak self] id in self?.terminals?.agentsDidChange(in: id) }
        sessions.onUpdate = { [weak self] update in self?.alert(update) }
        notifications?.isInView = { [weak self] id in self?.terminals?.isInView(id) == true }
        notifications?.isOpen = { [weak self] id in self?.terminals?.isOpen(id) == true }
        notifications?.onOpen = { [weak self] id in self?.terminals?.reveal(id) }
    }

    /// Listens for the hooks, after clearing what earlier runs left behind.
    func start() {
        AgentSocketListener.removeStaleSockets()
        let listener = AgentSocketListener(url: socket) { [weak self] event in
            self?.apply(event)
        }
        do {
            try listener.start()
            self.listener = listener
        } catch {
            logger.error("agent socket unavailable at \(listener.url.path, privacy: .public): \(error, privacy: .public)")
        }
    }

    /// Once the saved terminals are back, so their shims are kept.
    func removeStaleShims() {
        AgentShims.removeStale { [weak self] id in self?.terminals?.isOpen(id) == true }
    }

    /// At quit.
    func stop() {
        AgentShims.removeAll(root: shims)
        if case .desktop(_, let sounds) = output { sounds.silence() }
        listener?.stop()
        launched.values.forEach { $0.exit.cancel() }
        launched = [:]
    }

    func apply(_ event: AgentEvent) {
        guard event.kind != .launched else { return watch(event) }
        // A session that has left its terminal still runs its hooks with the
        // terminal's environment: Claude Code moves one to a background
        // process when asked to at exit. Its agent's process has gone. One
        // still running whose launch Flow missed is watched from here on.
        if let pid = event.pid, launched[pid] == nil {
            guard AgentEnvironment.isRunning(pid) else {
                logger.notice("agent event \(event.kind.rawValue, privacy: .public) dropped: agent \(pid) has left its terminal")
                return
            }
            watch(event)
        }
        sessions.apply(event)
    }

    func indicator(for terminals: some Sequence<UUID>) -> AgentIndicator? {
        sessions.indicator(for: terminals)
    }

    func status(of terminal: UUID) -> AgentStatus? {
        sessions.status(of: terminal)
    }

    func runningAgent(in terminal: UUID) -> String? {
        sessions.runningAgent(in: terminal)
    }

    /// A done dot and the notifications a terminal posted go once the user
    /// looks at it. Waiting stays until the agent moves on.
    func markSeenIfInView(_ terminal: UUID) {
        guard terminals?.isInView(terminal) == true else { return }
        sessions.markSeen(terminal)
        clearNotifications(for: terminal)
    }

    func terminalDidFocus(_ terminal: UUID) {
        clearNotifications(for: terminal)
        markSeenIfInView(terminal)
    }

    /// An OSC 9 or OSC 777 notification: the agent's own news, or the
    /// terminal's to post.
    func route(notification title: String, body: String, from terminal: UUID, workspace: (id: UUID, name: String)?, cwd: String) {
        switch sessions.route(notification: body, from: terminal, workspaceID: workspace?.id, cwd: cwd, at: Date()) {
        case .event(let event):
            sessions.apply(event)
        case .ignore:
            break
        case .post:
            post(title: title, body: body, subtitle: workspace?.name ?? "", from: terminal)
        }
    }

    /// An OSC 9;4 progress report taken down by the program that kept it up.
    func progressRemoved(in terminal: UUID) {
        sessions.progressRemoved(in: terminal, at: Date())
    }

    func post(title: String, body: String, subtitle: String, from terminal: UUID, evenIfInView: Bool = false) {
        notifications?.post(title: title, body: body, subtitle: subtitle, from: terminal, evenIfInView: evenIfInView)
    }

    /// Sessions and shims of terminals that have closed would otherwise
    /// linger, and their ids are never reused.
    func forgetClosedTerminals() {
        let open = terminals?.openTerminals() ?? []
        for id in sessions.terminals where !open.contains(id) {
            sessions.remove(id)
        }
        for (pid, agent) in launched where !open.contains(agent.terminal) {
            agent.exit.cancel()
            launched[pid] = nil
        }
        for closed in known.subtracting(open) {
            AgentShims.remove(surface: closed, root: shims)
        }
        known = open
        notifications?.clearClosed()
    }

    /// An agent that crashes or is killed runs no hook to end its session,
    /// so its process exiting ends it.
    private func watch(_ event: AgentEvent) {
        guard let pid = event.pid, pid > 0, let terminal = event.surfaceID, terminals?.isOpen(terminal) == true else { return }
        launched[pid]?.exit.cancel()
        let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        exit.setEventHandler { [weak self] in
            Task { @MainActor in self?.agentExited(pid) }
        }
        launched[pid] = (terminal, exit)
        exit.resume()
        // One gone before Flow read the event ends its session now, rather
        // than when the source's event comes round.
        if !AgentEnvironment.isRunning(pid) { agentExited(pid) }
    }

    /// An agent can start another in its terminal, such as Claude running
    /// `codex exec`, so the session ends with the last of them.
    private func agentExited(_ pid: pid_t) {
        guard let agent = launched.removeValue(forKey: pid) else { return }
        agent.exit.cancel()
        guard !launched.values.contains(where: { $0.terminal == agent.terminal }) else { return }
        sessions.agentExited(in: agent.terminal, at: Date())
    }

    private func clearNotifications(for terminal: UUID) {
        notifications?.clear(for: terminal)
    }

    private func alert(_ update: AgentSessionStore.Update) {
        guard let terminals, let kind = AgentAlertKind(update: update, isVisible: terminals.isInView(update.surface)),
            let names = terminals.names(of: update.surface)
        else { return }
        let title = [names.workspace, names.title, names.directory?.abbreviatingHome].compactMap { $0 }.first { !$0.isEmpty } ?? "Flow"
        let alert = AgentAlert.make(kind, for: update, title: title, options: options())
        switch output {
        case .recorder(let record):
            record(alert, update.surface)
        case .desktop(let notifications, let sounds):
            if let sound = alert.sound {
                sounds.play(sound.kind, named: sound.name)
            }
            guard let notification = alert.notification else { return }
            notifications.post(title: notification.title, body: notification.body, subtitle: "", from: update.surface, replacing: "agent", silent: true)
        }
    }
}
