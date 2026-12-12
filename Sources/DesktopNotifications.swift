import AppKit
import UserNotifications

/// Posts the notifications programs send with OSC 9 and OSC 777. Clicking one
/// brings the terminal that sent it to the front, and focusing that terminal
/// clears whatever it had posted.
final class DesktopNotifications: NSObject, UNUserNotificationCenterDelegate {
    /// Called with the id of the terminal whose notification was clicked.
    var onOpen: ((UUID) -> Void)?
    /// True when the terminal is already in front of the user, in which case
    /// its notifications are dropped.
    var isInView: ((UUID) -> Bool)?
    /// False once the terminal has closed.
    var isOpen: ((UUID) -> Bool)?

    private let center = UNUserNotificationCenter.current()
    private var delivered: [UUID: Set<String>] = [:]

    override init() {
        super.init()
        center.delegate = self
    }

    /// A notification posted with the `replacing` key of one still delivered
    /// takes its place, so a terminal shows only the latest of that kind.
    /// Callers that play their own sound post it `silent`.
    func post(
        title: String, body: String, subtitle: String, from terminal: UUID, evenIfInView: Bool = false,
        replacing key: String? = nil, silent: Bool = false
    ) {
        guard evenIfInView || isInView?(terminal) != true else { return }
        clearClosed()
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            if let error { logger.warning("notification permission failed: \(error)") }
            guard granted, let self else { return }

            let content = UNMutableNotificationContent()
            content.title = title
            content.subtitle = subtitle
            content.body = body
            content.sound = silent ? nil : .default
            content.userInfo = Self.userInfo(from: terminal, evenIfInView: evenIfInView)
            let id = key.map { "\($0).\(terminal.uuidString)" } ?? UUID().uuidString
            self.center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { error in
                if let error {
                    logger.warning("notification failed: \(error)")
                    return
                }
                DispatchQueue.main.async { self.delivered[terminal, default: []].insert(id) }
            }
        }
    }

    func clear(for terminal: UUID) {
        guard let ids = delivered.removeValue(forKey: terminal) else { return }
        center.removeDeliveredNotifications(withIdentifiers: Array(ids))
    }

    /// Notifications of closed terminals could no longer bring anything to
    /// the front.
    func clearClosed() {
        for closed in delivered.keys where isOpen?(closed) == false {
            clear(for: closed)
        }
    }

    /// The user may have brought the terminal into view while the
    /// notification was being posted, so it is checked again as it arrives.
    static func userInfo(from terminal: UUID, evenIfInView: Bool) -> [AnyHashable: Any] {
        ["terminal": terminal.uuidString, "evenIfInView": evenIfInView]
    }

    static func presentation(for userInfo: [AnyHashable: Any], isInView: (UUID) -> Bool) -> UNNotificationPresentationOptions {
        let terminal = (userInfo["terminal"] as? String).flatMap(UUID.init(uuidString:))
        return presentation(from: terminal, evenIfInView: userInfo["evenIfInView"] as? Bool ?? false, isInView: isInView)
    }

    static func presentation(from terminal: UUID?, evenIfInView: Bool, isInView: (UUID) -> Bool) -> UNNotificationPresentationOptions {
        guard let terminal, !evenIfInView, isInView(terminal) else { return [.banner, .sound, .list] }
        return []
    }

    private static func terminal(of notification: UNNotification) -> UUID? {
        (notification.request.content.userInfo["terminal"] as? String).flatMap(UUID.init(uuidString:))
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Without this, macOS hides notifications while Flow is the active app,
    /// even when they come from a workspace that is not on screen.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let userInfo = notification.request.content.userInfo
        DispatchQueue.main.async {
            completionHandler(Self.presentation(for: userInfo) { self.isInView?($0) == true })
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        DispatchQueue.main.async {
            if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
                let terminal = Self.terminal(of: response.notification)
            {
                self.onOpen?(terminal)
            }
            completionHandler()
        }
    }
}
