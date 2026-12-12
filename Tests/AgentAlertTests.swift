import AppKit
import XCTest

@MainActor
final class AgentAlertTests: XCTestCase {
    let surface = UUID()

    func update(
        _ kind: AgentEvent.Kind, from previous: AgentSessionStore.State? = .working, previousDetail: String? = nil,
        state: AgentSessionStore.State = .working, detail: String? = nil, attention: String? = nil
    ) -> AgentSessionStore.Update {
        let at = Date()
        let old = previous.map { AgentSessionStore.Session(agent: "test", sessionID: "s", state: $0, detail: previousDetail, startedAt: at, updatedAt: at) }
        let new = AgentSessionStore.Session(agent: "test", sessionID: "s", state: state, detail: detail, attention: attention, startedAt: at, updatedAt: at)
        return AgentSessionStore.Update(surface: surface, kind: kind, previous: old, session: new)
    }

    /// Every event kind, in and out of view, and a wait repeated or not.
    func testWhichEventsAlert() {
        let rows: [(String, AgentSessionStore.Update, out: AgentAlertKind?)] = [
            ("waiting", update(.needsInput, state: .waiting, detail: "permission_prompt"), .needsInput),
            (
                "the same wait again",
                update(.needsInput, from: .waiting, previousDetail: "permission_prompt", state: .waiting, detail: "permission_prompt"), nil
            ),
            (
                "a wait for something else",
                update(.needsInput, from: .waiting, previousDetail: "agent_needs_input", state: .waiting, detail: "permission_prompt"), .needsInput
            ),
            ("a finished turn", update(.turnEnded, state: .idle), .finished),
            ("attention with text", update(.attention, attention: "look here"), .finished),
            ("attention without text", update(.attention), nil),
            ("attention with blank text", update(.attention, attention: " "), nil),
            ("session started", update(.sessionStarted), nil),
            ("turn started", update(.turnStarted), nil),
            ("working", update(.working), nil),
            ("session ended", update(.sessionEnded, state: .ended), nil),
            ("launched", update(.launched), nil),
            ("unknown", update(.unknown), nil),
        ]
        for (name, update, out) in rows {
            XCTAssertEqual(AgentAlertKind(update: update, isVisible: false), out, "\(name), out of view")
            XCTAssertNil(AgentAlertKind(update: update, isVisible: true), "\(name), in view")
        }
    }

    func testABurstPlaysOnce() {
        var throttle = AgentSoundThrottle()
        let start = Date()
        XCTAssertTrue(throttle.allows(.finished, at: start))
        XCTAssertFalse(throttle.allows(.finished, at: start.addingTimeInterval(0.1)))
        XCTAssertTrue(throttle.allows(.needsInput, at: start.addingTimeInterval(0.1)))
        XCTAssertTrue(throttle.allows(.finished, at: start.addingTimeInterval(0.5)))
    }

    func testTheDefaultSoundsExist() throws {
        for kind in [AgentAlertKind.needsInput, .finished] {
            let name = FlowOptions().value(AgentAlert.soundOption(kind))
            XCTAssertNotNil(NSSound(named: name))
            XCTAssertTrue(FlowOption.sounds.contains(name))
        }
    }

    func testAlertsFollowTheSettings() throws {
        let waiting = update(.needsInput, state: .waiting, detail: "permission_prompt")
        let finished = update(.turnEnded, state: .idle)
        let attention = update(.attention, attention: "look here")

        var alert = AgentAlert.make(.needsInput, for: waiting, title: "t", options: FlowOptions())
        XCTAssertEqual(alert.sound?.name, "Ping")
        XCTAssertNotNil(alert.notification)

        var options = FlowOptions(ConfigDocument("agent-needs-input-sound = none\nagent-needs-input-notification = false\n"))
        XCTAssertEqual(AgentAlert.make(.needsInput, for: waiting, title: "t", options: options), AgentAlert())

        options = FlowOptions(ConfigDocument("agent-finished-sound = Basso\n"))
        alert = AgentAlert.make(.finished, for: finished, title: "t", options: options)
        XCTAssertEqual(alert.sound?.name, "Basso")
        XCTAssertNotNil(alert.notification)

        options = FlowOptions(ConfigDocument("agent-finished-notification = false\n"))
        XCTAssertNil(AgentAlert.make(.finished, for: attention, title: "t", options: options).notification)
    }
}
