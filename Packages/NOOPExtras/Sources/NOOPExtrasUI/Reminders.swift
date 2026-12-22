#if os(iOS)
import NOOPExtras
import UserNotifications

/// Local dose reminders, one per slot and day for medicine and one for supplements, with Taken and Skip on the notification itself.
@MainActor
final class Reminders: NSObject, UNUserNotificationCenterDelegate {
    nonisolated static let category = "noop.extras.dose"
    private let center = UNUserNotificationCenter.current()
    weak var model: ExtrasApp?
    /// NOOP's own handler. Everything that isn't a dose reminder goes on to it, unchanged.
    nonisolated(unsafe) private weak var noop: UNUserNotificationCenterDelegate?

    func start(_ model: ExtrasApp) {
        self.model = model
        guard center.delegate !== self else { return }
        noop = center.delegate
        center.delegate = self
        center.setNotificationCategories([UNNotificationCategory(
            identifier: Self.category,
            actions: [UNNotificationAction(identifier: "taken", title: "Taken"),
                      UNNotificationAction(identifier: "skip", title: "Skip")],
            intentIdentifiers: [])])
    }

    /// Asks once, the first time a time is set. Returns false if notifications are off for the app.
    func allow() async -> Bool {
        if ProcessInfo.processInfo.arguments.contains("--demo-food") { return true }    // no system prompt in UI tests
        return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// Replaces every scheduled dose reminder with the current plan.
    func reschedule(_ plan: [Reminder]) async {
        let old = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("dose-") }
        center.removePendingNotificationRequests(withIdentifiers: old)
        for r in plan {
            guard !Task.isCancelled else { return }
            let content = UNMutableNotificationContent()
            content.title = r.names.joined(separator: ", ")
            content.body = "\(r.kind.title), \(r.slot.slotTitle.lowercased()): not logged yet"
            content.sound = .default
            content.categoryIdentifier = Self.category
            content.userInfo = ["slot": r.slot, "products": r.productIDs, "at": r.fireAt.timeIntervalSince1970]
            let when = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: r.fireAt)
            try? await center.add(UNNotificationRequest(identifier: r.id, content: content,
                                                        trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false)))
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping @Sendable () -> Void) {
        let content = response.notification.request.content
        guard content.categoryIdentifier == Self.category else {
            guard let forward = noop?.userNotificationCenter(_:didReceive:withCompletionHandler:) else { return done() }
            return forward(center, response, done)
        }
        let status: DoseStatus? = switch response.actionIdentifier {
        case "taken": .taken
        case "skip": .skipped
        default: nil                                                   // a plain tap just opens the app
        }
        guard let status, let slot = content.userInfo["slot"] as? String, let ids = content.userInfo["products"] as? [String],
              let at = content.userInfo["at"] as? TimeInterval else { return done() }
        Task { @MainActor in
            self.model?.logSlot(slot, products: ids, status: status, due: Date(timeIntervalSince1970: at))
            done()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping @Sendable (UNNotificationPresentationOptions) -> Void) {
        guard notification.request.content.categoryIdentifier != Self.category,
              let forward = noop?.userNotificationCenter(_:willPresent:withCompletionHandler:) else { return done([.banner, .sound]) }
        forward(center, notification, done)
    }
}
#endif
