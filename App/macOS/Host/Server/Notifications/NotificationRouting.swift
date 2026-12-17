import AppKit
import CoreGraphics

@MainActor
final class NotificationRouting {
    static let shared = NotificationRouting()
    weak var mac: (any MacAlerts)?
    var macVisibleTasks: [String] = []
    var onCameToFront: () -> Void = {}

    func shouldNotifyMac(taskID: String) -> Bool {
        macUsedAt == nil || !macVisibleTasks.contains(taskID)
    }

    /// How long the Mac goes without input before it stops counting as in use,
    /// so a Mac left unlocked with Atrium in front doesn't keep every alert.
    private static let macIdleTimeout: Duration = .seconds(5 * 60)

    /// When the Mac last had keyboard or pointer input, if Atrium is frontmost
    /// on an unlocked screen and that input was recent.
    private var macUsedAt: Date? {
        guard NSApplication.shared.isActive, !isScreenLocked,
              let anyInput = CGEventType(rawValue: ~0) else { return nil }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        guard .seconds(idle) < Self.macIdleTimeout else { return nil }
        return .now - idle
    }

    /// Atrium stays the active app while the screen is locked.
    private var isScreenLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool == true
    }
}
