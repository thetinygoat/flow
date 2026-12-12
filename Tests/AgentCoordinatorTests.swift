import XCTest

@MainActor
final class AgentCoordinatorTests: XCTestCase {
    private final class Terminals: AgentTerminalDirectory {
        var open: Set<UUID> = []
        var inView: Set<UUID> = []
        var changed: [UUID] = []

        func isOpen(_ terminal: UUID) -> Bool { open.contains(terminal) }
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

    private func coordinator() -> AgentCoordinator {
        terminals.open = [terminal]
        return AgentCoordinator(
            terminals: terminals, options: { FlowOptions(ConfigDocument("")) }, socket: URL(fileURLWithPath: "/nonexistent"),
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
}
