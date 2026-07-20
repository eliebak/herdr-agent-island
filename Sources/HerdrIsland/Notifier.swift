import Foundation
import UserNotifications

/// Visual-only notifications (Elie keeps sounds off). One notification per
/// pane, replaced in place; cleared as soon as the pane is seen.
///
/// UNUserNotificationCenter requires a real app bundle — when running the bare
/// executable (`swift run`, `--probe`) everything here becomes a no-op.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    let enabled = Bundle.main.bundleIdentifier != nil
    var onActivate: ((_ paneId: String) -> Void)?

    func setup() {
        guard enabled else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .badge]) { _, _ in }
    }

    func notify(paneId: String, title: String, body: String) {
        guard enabled else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = nil
        content.userInfo = ["pane_id": paneId]
        let request = UNNotificationRequest(
            identifier: Self.identifier(for: paneId),
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    func clear(paneId: String) {
        guard enabled else { return }
        let ids = [Self.identifier(for: paneId)]
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: ids)
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    func clearAll() {
        guard enabled else { return }
        let center = UNUserNotificationCenter.current()
        center.removeAllDeliveredNotifications()
        center.removeAllPendingNotificationRequests()
    }

    private static func identifier(for paneId: String) -> String { "herdr-\(paneId)" }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if let paneId = response.notification.request.content.userInfo["pane_id"] as? String {
            DispatchQueue.main.async { self.onActivate?(paneId) }
        }
        completionHandler()
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner])
    }
}
