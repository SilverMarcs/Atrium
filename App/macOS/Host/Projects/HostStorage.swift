import Foundation

/// Where the host keeps its data in Application Support.
nonisolated enum HostStorage {
    static let directory = HostProtocol.applicationSupportFolder(
        appBundleIdentifier: Bundle.main.bundleIdentifier ?? "com.SilverMarcs.Atrium"
    )
}
