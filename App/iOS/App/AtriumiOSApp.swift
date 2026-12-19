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
                    if !hosts.hosts.isEmpty { await PushSubscriptions.shared.register() }
                }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            hosts.setActive(phase == .active)
            if phase == .active { DeliveredNotifications.clearAll() }
        }
    }
}
