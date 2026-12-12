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

    private func event(_ kind: AgentEvent.Kind) -> AgentEvent {
        AgentEvent(agent: "claude", kind: kind, sessionID: "s", surfaceID: terminal, workspaceID: nil, cwd: "/", at: Date())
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
        XCTAssertNil(alerts.last?.0.notification)
        XCTAssertNil(alerts.last?.0.sound)
    }

    func testClosedTerminalsAreForgotten() {
        let agents = coordinator()
        agents.apply(event(.sessionStarted))
        XCTAssertEqual(agents.runningAgent(in: terminal), "claude")
        terminals.open = []
        agents.forgetClosedTerminals()
        XCTAssertNil(agents.runningAgent(in: terminal))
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
