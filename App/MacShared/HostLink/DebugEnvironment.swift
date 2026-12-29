#if DEBUG
import Foundation

/// launchd starts the host, so what a development build of the app is
/// launched with, such as `DIFFS_RELAY_URL`, reaches it through their shared
/// defaults instead.
nonisolated enum DebugEnvironment {
    private static let key = "debug.environment"
    private static let names = ["CLAUDE_CONFIG_DIR", "CODEX_HOME"]

    /// Hands the app's on, and says whether that changed anything.
    static func pass() -> Bool {
        let environment = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("DIFFS_") || names.contains($0.key) }
        guard environment != UserDefaults.standard.dictionary(forKey: key) as? [String: String] else { return false }
        UserDefaults.standard.set(environment, forKey: key)
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        return true
    }

    /// Takes it on, before anything reads it.
    static func adopt() {
        for (name, value) in UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:] { setenv(name, value, 1) }
    }
}
#endif
