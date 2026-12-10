import Foundation
import UserNotifications

/// Delivers native macOS notifications for profile switch results.
@MainActor
final class NotificationService {
    private var hasRequestedAuthorization = false

    init() {}

    /// Posts a local macOS notification if notifications are enabled and running inside an app bundle.
    func post(title: String, body: String, enabled: Bool) {
        guard enabled, isRunningInAppBundle() else { return }

        let center = UNUserNotificationCenter.current()
        if !hasRequestedAuthorization {
            hasRequestedAuthorization = true
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "gitswitcher.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        center.add(request) { _ in }
    }

    private func isRunningInAppBundle() -> Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }
}
