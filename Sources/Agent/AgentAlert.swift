import Foundation

/// Why an agent in a terminal the user isn't looking at calls for them. The
/// one place that decides whether an event alerts at all; sounds and
/// notifications both start from it, and each has a setting per kind.
enum AgentAlertKind: Equatable, Hashable {
    case needsInput
    /// A finished turn, or the agent asking for attention.
    case finished

    /// Nil when the user is looking at the terminal, when the agent waits
    /// again for what it was already waiting for, and for attention with
    /// nothing to say.
    init?(update: AgentSessionStore.Update, isVisible: Bool) {
        guard !isVisible else { return nil }
        switch update.kind {
        case .needsInput:
            guard !update.repeatsWait else { return nil }
            self = .needsInput
        case .turnEnded:
            self = .finished
        case .attention:
            guard update.session.attention.nonEmpty != nil else { return nil }
            self = .finished
        case .sessionStarted, .turnStarted, .working, .sessionEnded, .launched, .unknown:
            return nil
        }
    }
}

/// The sound and notification for an agent in a terminal the user is not
/// looking at, as they set them up in Settings: one choice for an agent that
/// needs them and one for an agent that has finished.
struct AgentAlert: Equatable {
    var sound: (kind: AgentAlertKind, name: String)?
    var notification: AgentNotification?

    static func make(_ kind: AgentAlertKind, for update: AgentSessionStore.Update, title: String, options: FlowOptions) -> AgentAlert {
        var alert = AgentAlert()
        let name = options.value(soundOption(kind))
        if !name.isEmpty { alert.sound = (kind, name) }
        if options.value(notificationOption(kind)) {
            alert.notification = AgentNotification.make(kind, for: update, title: title)
        }
        return alert
    }

    static func soundOption(_ kind: AgentAlertKind) -> ConfigSetting<String> {
        kind == .needsInput ? FlowOption.needsInputSound : FlowOption.finishedSound
    }

    private static func notificationOption(_ kind: AgentAlertKind) -> ConfigSetting<Bool> {
        kind == .needsInput ? FlowOption.needsInputNotification : FlowOption.finishedNotification
    }

    static func == (lhs: AgentAlert, rhs: AgentAlert) -> Bool {
        lhs.sound?.kind == rhs.sound?.kind && lhs.sound?.name == rhs.sound?.name && lhs.notification == rhs.notification
    }
}
