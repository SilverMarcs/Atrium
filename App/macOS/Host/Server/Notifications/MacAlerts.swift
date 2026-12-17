import Foundation

/// Alerts on this Mac. The host decides when to alert, as it does for
/// phones; the app it runs in shows the alerts and opens what they're about.
@MainActor
protocol MacAlerts: AnyObject {
    /// T3 supplies the alert text for completions and pending requests.
    func alert(taskID: String, title: String, projectName: String, body: String, projectIcon: Data?)
    /// A saved command rang the terminal bell, as a program waiting on a
    /// reply does. Its project is named while it's still there.
    func alert(commandID: UUID, commandName: String, workspaceID: UUID?, workspaceName: String?)
    /// Everything counts as seen: drop this Mac's alerts and badge.
    func clearAlerts()
}
