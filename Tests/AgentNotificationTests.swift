import XCTest

@MainActor
final class AgentNotificationTests: XCTestCase {
    let surface = UUID()

    func update(
        _ kind: AgentEvent.Kind, from previous: AgentSessionStore.State? = .working, previousDetail: String? = nil,
        state: AgentSessionStore.State, detail: String? = nil, attention: String? = nil
    ) -> AgentSessionStore.Update {
        let at = Date()
        let old = previous.map { AgentSessionStore.Session(agent: "test", sessionID: "s", state: $0, detail: previousDetail, startedAt: at, updatedAt: at) }
        let new = AgentSessionStore.Session(agent: "test", sessionID: "s", state: state, detail: detail, attention: attention, startedAt: at, updatedAt: at)
        return AgentSessionStore.Update(surface: surface, kind: kind, previous: old, session: new)
    }

    /// The words, for an update that alerts; which ones do is `AgentAlertTests`'.
    func notification(_ update: AgentSessionStore.Update) -> AgentNotification? {
        AgentAlertKind(update: update, isVisible: false).map { AgentNotification.make($0, for: update, title: "~/Code/flow") }
    }

    func testWaitingNamesTheReasonWhenItKnowsIt() {
        XCTAssertEqual(
            notification(update(.needsInput, state: .waiting, detail: "permission_prompt")),
            AgentNotification(title: "~/Code/flow", body: "Needs permission"))
        XCTAssertEqual(notification(update(.needsInput, state: .waiting, detail: "permission"))?.body, "Needs permission")
        XCTAssertEqual(notification(update(.needsInput, state: .waiting, detail: "agent_needs_input"))?.body, "Waiting for your input")
        XCTAssertEqual(notification(update(.needsInput, state: .waiting, detail: "question"))?.body, "Waiting for your input")
        XCTAssertEqual(notification(update(.needsInput, state: .waiting))?.body, "Waiting for your input")
        XCTAssertEqual(notification(update(.needsInput, state: .waiting, detail: " "))?.body, "Waiting for your input")
    }

    func testWaitingShowsAReasonGivenInWords() {
        XCTAssertEqual(
            notification(update(.needsInput, state: .waiting, detail: "Approval requested: git push origin main")),
            AgentNotification(title: "~/Code/flow", body: "Approval requested: git push origin main"))
    }

    func testClaudesReasonsKeepTheirWording() {
        XCTAssertEqual(notification(update(.needsInput, state: .waiting, detail: "elicitation_dialog"))?.body, "Has a question for you")
        XCTAssertEqual(notification(update(.needsInput, state: .waiting, detail: "elicitation_url_dialog"))?.body, "Needs you to open a link")
    }

    func testANewReasonToWaitIsNamed() {
        XCTAssertEqual(
            notification(update(.needsInput, from: .waiting, previousDetail: "agent_needs_input", state: .waiting, detail: "permission_prompt"))?.body,
            "Needs permission")
    }

    func testAFinishedTurnShowsTheLastMessage() {
        XCTAssertEqual(notification(update(.turnEnded, state: .idle, detail: "All done"))?.body, "All done")
        XCTAssertEqual(notification(update(.turnEnded, state: .idle))?.body, "Finished")
        XCTAssertEqual(notification(update(.turnEnded, state: .idle, detail: "  "))?.body, "Finished")
    }

    func testAttentionShowsItsMessage() {
        XCTAssertEqual(notification(update(.attention, state: .working, attention: "look here"))?.body, "look here")
    }

}
