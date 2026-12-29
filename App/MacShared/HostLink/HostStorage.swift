import Foundation

/// Where the host keeps its data in Application Support. A build with its own
/// bundle identifier, such as a second development host, keeps its own.
nonisolated enum HostStorage {
    static let directory = HostProtocol.applicationSupportFolder(
        appBundleIdentifier: Bundle.main.bundleIdentifier ?? "com.SilverMarcs.Atrium"
    )

    /// The images, screenshots and recordings that chats show, each deleted a
    /// week after it was made. macOS would clear them from its temporary folder
    /// after about three days.
    static let media = directory.appending(path: "Media", directoryHint: .isDirectory)
}
