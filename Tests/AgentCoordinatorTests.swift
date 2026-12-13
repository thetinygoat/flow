import XCTest

@MainActor
final class AgentCoordinatorTests: XCTestCase {
    private final class Terminals: AgentTerminalDirectory {
        var open: Set<UUID> = []
        var inView: Set<UUID> = []
        var changed: [UUID] = []

        func isOpen(_ terminal: UUID) -> Bool { open.contains(terminal) }
        func openTerminals() -> Set<UUID> { open }
        func isInView(_ terminal: UUID) -> Bool { inView.contains(terminal) }
        func names(of terminal: UUID) -> AgentCoordinator.TerminalNames? {
            open.contains(terminal) ? .init(workspace: "flow", title: "zsh", directory: nil) : nil
        }
        func reveal(_ terminal: UUID) {}
        func agentsDidChange(in terminal: UUID) { changed.append(terminal) }
    }

    private let terminal = UUID()
    private let terminals = Terminals()
    private var alerts: [(AgentAlert, UUID)] = []
    private let shims = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: shims)
        super.tearDown()
    }

    private func coordinator() -> AgentCoordinator {
        terminals.open = [terminal]
        return AgentCoordinator(
            terminals: terminals, options: { FlowOptions(ConfigDocument("")) }, socket: URL(fileURLWithPath: "/nonexistent"), shims: shims,
            present: { [unowned self] in alerts.append(($0, $1)) })
    }

    private func event(_ kind: AgentEvent.Kind, from pid: Int32? = nil, at: Date = Date()) -> AgentEvent {
        AgentEvent(agent: "claude", kind: kind, sessionID: "s", surfaceID: terminal, workspaceID: nil, cwd: "/", at: at, pid: pid)
    }

    func testAnAgentWaitingOutOfViewAsksForANotification() throws {
        let agents = coordinator()
        agents.apply(event(.sessionStarted))
        agents.apply(event(.needsInput))
        let (alert, from) = try XCTUnwrap(alerts.last)
        XCTAssertEqual(from, terminal)
        XCTAssertEqual(alert.notification?.title, "flow", "named for the workspace")
        XCTAssertNotNil(alert.sound)
        XCTAssertEqual(terminals.changed.last, terminal)
    }

    func testAnAgentWaitingInViewAsksForNone() {
        let agents = coordinator()
        terminals.inView = [terminal]
        agents.apply(event(.sessionStarted))
        agents.apply(event(.needsInput))
        XCTAssertTrue(alerts.isEmpty)
    }

    func testClosedTerminalsAreForgotten() {
        let agents = coordinator()
        agents.apply(event(.sessionStarted))
        XCTAssertEqual(agents.runningAgent(in: terminal), "claude")
        terminals.open = []
        agents.forgetClosedTerminals()
        XCTAssertNil(agents.runningAgent(in: terminal))
    }

    func testAnAgentThatTakesItsProgressDownStopsWorkingWithoutAnAlert() {
        let agents = coordinator()
        agents.apply(event(.turnStarted))
        XCTAssertEqual(agents.indicator(for: [terminal]), .working)
        terminals.changed = []
        agents.progressRemoved(in: terminal)
        XCTAssertNil(agents.indicator(for: [terminal]))
        XCTAssertEqual(terminals.changed, [terminal])
        XCTAssertTrue(alerts.isEmpty)
    }

    private func launched(_ pid: Int32) -> AgentEvent {
        AgentEvent(agent: "claude", kind: .launched, surfaceID: terminal, workspaceID: nil, cwd: "/", at: Date(), pid: pid)
    }

    private func waitUntil(_ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }

    func testAKilledAgentsSessionEnds() throws {
        let agents = coordinator()
        let agent = Process()
        agent.executableURL = URL(fileURLWithPath: "/bin/sleep")
        agent.arguments = ["30"]
        try agent.run()
        defer { if agent.isRunning { agent.terminate() } }
        agents.apply(launched(agent.processIdentifier))
        agents.apply(event(.turnStarted))
        XCTAssertNotNil(agents.indicator(for: [terminal]))
        kill(agent.processIdentifier, SIGKILL)
        waitUntil { agents.runningAgent(in: terminal) == nil }
        XCTAssertNil(agents.runningAgent(in: terminal))
        XCTAssertNil(agents.indicator(for: [terminal]))
    }

    func testAnAgentGoneBeforeItsLaunchIsReadEndsAtOnce() throws {
        let agents = coordinator()
        let agent = Process()
        agent.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try agent.run()
        agent.waitUntilExit()
        agents.apply(event(.turnStarted))
        agents.apply(launched(agent.processIdentifier))
        XCTAssertNil(agents.runningAgent(in: terminal))
    }

    func testAnAgentStartedByAnotherEndsNothingWhenItExits() throws {
        let agents = coordinator()
        let outer = Process()
        outer.executableURL = URL(fileURLWithPath: "/bin/sleep")
        outer.arguments = ["30"]
        try outer.run()
        defer { if outer.isRunning { outer.terminate() } }
        agents.apply(launched(outer.processIdentifier))
        agents.apply(event(.turnStarted))
        let inner = Process()
        inner.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try inner.run()
        inner.waitUntilExit()
        agents.apply(launched(inner.processIdentifier))
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertNotNil(agents.indicator(for: [terminal]), "the outer agent is still working")
        kill(outer.processIdentifier, SIGKILL)
        waitUntil { agents.runningAgent(in: terminal) == nil }
        XCTAssertNil(agents.runningAgent(in: terminal))
    }

    /// Claude Code can move a session to a background process as it exits.
    /// The session goes on running its hooks with the terminal's environment.
    func testAnAgentThatHasLeftItsTerminalNoLongerReportsToIt() throws {
        let agents = coordinator()
        let agent = Process()
        agent.executableURL = URL(fileURLWithPath: "/bin/sleep")
        agent.arguments = ["30"]
        try agent.run()
        defer { if agent.isRunning { agent.terminate() } }
        let pid = agent.processIdentifier
        agents.apply(launched(pid))
        agents.apply(event(.turnStarted, from: pid))
        XCTAssertEqual(agents.indicator(for: [terminal]), .working)
        kill(pid, SIGKILL)
        agent.waitUntilExit()
        waitUntil { agents.runningAgent(in: terminal) == nil }
        agents.apply(event(.sessionStarted, from: pid, at: Date() + 1))
        agents.apply(event(.turnStarted, from: pid, at: Date() + 2))
        XCTAssertNil(agents.runningAgent(in: terminal))
        XCTAssertNil(agents.indicator(for: [terminal]))
        agents.apply(event(.turnStarted, at: Date() + 3))
        XCTAssertEqual(agents.indicator(for: [terminal]), .working, "an event sent by hand names no agent")
    }

    func testAnAgentWhoseLaunchWasMissedIsWatchedFromItsFirstEvent() throws {
        let agents = coordinator()
        let agent = Process()
        agent.executableURL = URL(fileURLWithPath: "/bin/sleep")
        agent.arguments = ["30"]
        try agent.run()
        defer { if agent.isRunning { agent.terminate() } }
        agents.apply(event(.turnStarted, from: agent.processIdentifier))
        XCTAssertEqual(agents.indicator(for: [terminal]), .working)
        kill(agent.processIdentifier, SIGKILL)
        waitUntil { agents.runningAgent(in: terminal) == nil }
        XCTAssertNil(agents.indicator(for: [terminal]))
    }

    func testAHookSentBeforeTheAgentExitedIsDroppedThoughNoSessionHadStarted() throws {
        let agents = coordinator()
        let sent = Date()
        let agent = Process()
        agent.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try agent.run()
        agent.waitUntilExit()
        agents.apply(launched(agent.processIdentifier))
        agents.apply(AgentEvent(agent: "codex", kind: .sessionStarted, sessionID: "s", surfaceID: terminal, workspaceID: nil, cwd: "/", at: sent))
        XCTAssertNil(agents.runningAgent(in: terminal))
        agents.apply(event(.sessionStarted))
        XCTAssertEqual(agents.runningAgent(in: terminal), "claude", "an agent started afterwards is shown")
    }

    func testAClosedTerminalsShimsGoAndTheRestStay() throws {
        let agents = coordinator()
        let other = UUID()
        terminals.open = [terminal, other]
        for id in [terminal, other] {
            try FileManager.default.createDirectory(atPath: AgentShims.directory(for: id, root: shims), withIntermediateDirectories: true)
        }
        agents.forgetClosedTerminals()
        terminals.open = [other]
        agents.forgetClosedTerminals()
        XCTAssertFalse(FileManager.default.fileExists(atPath: AgentShims.directory(for: terminal, root: shims)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: AgentShims.directory(for: other, root: shims)))
        agents.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: shims), "quitting removes them all")
    }
}
