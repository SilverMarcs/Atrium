import SwiftUI
import UserNotifications

@main
struct AtriumiOSApp: App {
    @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @Environment(\.scenePhase) private var scenePhase

    private var hosts: HostDirectory { appDelegate.hosts }

    var body: some Scene {
        WindowGroup {
            CompanionRootView()
                .environment(hosts)
                .onOpenURL(prefersInApp: true)
                .task { hosts.start() }
                .task(id: hosts.hosts.isEmpty) {
                    // Asks once to show alerts, then registers with APNs, which
                    // answers through the app delegate on every launch.
                    guard !hosts.hosts.isEmpty,
                          (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) == true else { return }
                    UIApplication.shared.registerForRemoteNotifications()
                }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            hosts.setActive(phase == .active)
            if phase == .active { DeliveredNotifications.clearAll() }
        }
    }
}
