import Foundation

extension UserDefaults {
    /// The App Group the iOS app shares with its share extension.
    nonisolated static let appGroupIdentifier = "group.com.SilverMarcs.Atrium"

    /// Where the iOS app and its share extension both find the paired hosts,
    /// this device's id and where new chats last started. The Mac keeps them
    /// in its own defaults. User defaults are safe to use from any thread.
    nonisolated(unsafe) static let appGroup: UserDefaults = {
        #if os(iOS)
        guard let shared = UserDefaults(suiteName: appGroupIdentifier) else { return .standard }
        moveToAppGroup(shared)
        return shared
        #else
        return .standard
        #endif
    }()

    #if os(iOS)
    /// Keys an earlier version kept in the app's own defaults. The first
    /// launch after updating copies them, so the share extension can reach
    /// the same hosts as the same device. The copies stay behind, so an
    /// earlier build installed again still finds them.
    private nonisolated static let sharedKeys = [
        "pairedHosts", "clientDeviceID", "newTaskHost", "newTaskWorkspaces", "newTaskProvider", "newTaskCheckout",
    ]
    private nonisolated static let sharedKeyPrefixes = ["debug.deviceToken.", "newTaskDefaults."]
    private nonisolated static let movedKey = "movedToAppGroup"

    private nonisolated static func moveToAppGroup(_ shared: UserDefaults) {
        // An extension's own defaults never held them.
        guard Bundle.main.bundleURL.pathExtension == "app", !shared.bool(forKey: movedKey) else { return }
        for (key, value) in UserDefaults.standard.dictionaryRepresentation()
        where sharedKeys.contains(key) || sharedKeyPrefixes.contains(where: key.hasPrefix) {
            // Anything the group already has is newer.
            if shared.object(forKey: key) == nil { shared.set(value, forKey: key) }
        }
        shared.set(true, forKey: movedKey)
    }
    #endif
}
