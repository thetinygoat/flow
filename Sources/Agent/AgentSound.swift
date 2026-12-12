import Foundation

/// Several sessions finishing together would otherwise stack the same sound.
struct AgentSoundThrottle {
    static let interval: TimeInterval = 0.3

    private var lastPlayed: [AgentAlertKind: Date] = [:]

    mutating func allows(_ sound: AgentAlertKind, at now: Date) -> Bool {
        if let last = lastPlayed[sound], now.timeIntervalSince(last) < Self.interval { return false }
        lastPlayed[sound] = now
        return true
    }
}
