import Foundation
import UserNotifications

/// Posts the idle, "no timer running" and daily advice notifications and routes their buttons back.
@MainActor
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    enum Kind: String, Sendable { case nudge = "presence.nudge", idle = "presence.idle", advicePlan = "advice.plan", adviceOpen = "advice.open" }
    enum Action: String, Sendable { case start, notNow, resume, keep, plan, open }

    /// The action is nil when the notification itself was clicked.
    var onAction: ((Kind, Action?) -> Void)?
    private var center: UNUserNotificationCenter { .current() }
    private var configured = false

    func configure() {
        guard !configured else { return }
        configured = true
        center.delegate = self
        // A notification from before a quit has nothing left to act on.
        let identifiers = [Kind.nudge, .idle, .advicePlan, .adviceOpen].map(\.rawValue)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Kind.nudge.rawValue, actions: [
                UNNotificationAction(identifier: Action.start.rawValue, title: "Start Timer"),
                UNNotificationAction(identifier: Action.notNow.rawValue, title: "Not Now")
            ], intentIdentifiers: []),
            UNNotificationCategory(identifier: Kind.idle.rawValue, actions: [
                UNNotificationAction(identifier: Action.resume.rawValue, title: "Resume"),
                UNNotificationAction(identifier: Action.keep.rawValue, title: "Keep Idle Time")
            ], intentIdentifiers: []),
            UNNotificationCategory(identifier: Kind.advicePlan.rawValue, actions: [
                UNNotificationAction(identifier: Action.plan.rawValue, title: "Plan for Today")
            ], intentIdentifiers: []),
            UNNotificationCategory(identifier: Kind.adviceOpen.rawValue, actions: [
                UNNotificationAction(identifier: Action.open.rawValue, title: "Open")
            ], intentIdentifiers: [])
        ])
    }

    /// Asks for permission the first time; without it the menu bar cues still appear.
    func post(_ kind: Kind, title: String, body: String) {
        guard configured else { return }
        Task {
            let allowed = await authorized()
            #if DEBUG
            print("[presence] notification \(kind.rawValue) allowed=\(allowed): \(title) — \(body)"); fflush(stdout)
            #endif
            guard allowed else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.categoryIdentifier = kind.rawValue
            try? await center.add(UNNotificationRequest(identifier: kind.rawValue, content: content, trigger: nil))
        }
    }

    func remove(_ kind: Kind) {
        guard configured else { return }
        center.removePendingNotificationRequests(withIdentifiers: [kind.rawValue])
        center.removeDeliveredNotifications(withIdentifiers: [kind.rawValue])
    }

    private func authorized() async -> Bool {
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional: return true
        case .notDetermined: return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        default: return false
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let category = response.notification.request.content.categoryIdentifier
        let identifier = response.actionIdentifier
        await MainActor.run {
            guard let kind = Kind(rawValue: category) else { return }
            if identifier == UNNotificationDismissActionIdentifier { return }
            onAction?(kind, Action(rawValue: identifier))
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}
