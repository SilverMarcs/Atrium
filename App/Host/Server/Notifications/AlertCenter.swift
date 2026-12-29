import AppKit
import UserNotifications

/// Shows this Mac's alerts, whether or not Diffs is open. The app bounces and
/// badges its Dock icon, and opens what an alert is about when it's clicked,
/// which starts it if need be.
@MainActor
final class AlertCenter: NSObject, MacAlerts, UNUserNotificationCenterDelegate {
    /// Tells the apps connected.
    var send: (MacEvent) -> Void = { _ in }

    func start() {
        NotificationRouting.shared.mac = self
        UNUserNotificationCenter.current().delegate = self
    }

    func alert(commandID: UUID, commandName: String, workspaceID: UUID?, workspaceName: String?) {
        send(.attention)
        guard let workspaceID, let workspaceName else { return }
        let content = UNMutableNotificationContent()
        content.title = workspaceName
        content.body = "\(commandName) needs attention"
        content.sound = .default
        content.userInfo = AlertTarget.command(workspaceID: workspaceID, commandID: commandID).userInfo
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    func alert(taskID: String, projectName: String, status: String, chatTitle: String, projectIcon: Data?) {
        let content = UNMutableNotificationContent()
        content.title = projectName
        content.subtitle = chatTitle
        content.body = status
        content.sound = .default
        content.userInfo = AlertTarget.task(id: taskID).userInfo
        Task {
            let notification: UNNotificationContent
            if let projectIcon,
               let updated = try? await ProjectNotificationContent.updating(
                content: content, title: projectName, imageData: projectIcon, conversationID: taskID
               ) {
                notification = updated
            } else {
                notification = content
            }
            // Delivery is already committed to this Mac. Recheck whether the
            // chat was opened while making the avatar, without switching to push.
            guard NotificationRouting.shared.destination(for: taskID, pushDevices: []) == .mac else { return }
            let request = UNNotificationRequest(identifier: "thread:\(taskID)", content: notification, trigger: nil)
            try? await UNUserNotificationCenter.current().add(request)
            send(.attention)
        }
    }

    func clearAlerts() {
        let center = UNUserNotificationCenter.current()
        center.removeAllDeliveredNotifications()
        Task { try? await center.setBadgeCount(0) }
        send(.clearAttention)
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    /// The app and the host share their notifications, so a click can reach either.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let target = AlertTarget(userInfo: response.notification.request.content.userInfo)
        // Also when Diffs is open: it may have no window.
        await HostMain.openDiffs(at: target?.url)
    }
}
