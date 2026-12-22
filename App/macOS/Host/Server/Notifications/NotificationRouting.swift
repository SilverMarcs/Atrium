import AppKit
import CoreGraphics

/// A task alert goes to one device, unless the foreground device already
/// shows the task. When Diffs is in the background everywhere, prefer a
/// recently used Mac, then the last companion that had Diffs in front.
@MainActor
final class NotificationRouting {
    static let shared = NotificationRouting()

    private init() {}

    /// Shows this Mac's alerts; the app the host runs in sets it.
    weak var mac: (any MacAlerts)?

    /// Companions in the foreground, by connection.
    private var companions: [UUID: NotificationPresence] = [:]
    private var lastCompanionID: UUID?
    var macTaskID: String?
    /// Both alert paths require current provider metadata, including for retained tasks.
    var isMainTask: (String) -> Bool = { _ in false }
    /// Diffs came to the front on a companion, or on this Mac when nil, so
    /// everything counts as seen and the other devices drop their alerts.
    var onCameToFront: (_ device: UUID?) -> Void = { _ in }

    func update(_ activity: ClientActivity, deviceID: UUID, connectionID: UUID) {
        let cameToFront = activity.isActive && companions[connectionID] == nil
        companions[connectionID] = activity.isActive
            ? NotificationPresence(deviceID: deviceID, taskID: activity.taskID, usedAt: .now)
            : nil
        if activity.isActive { lastCompanionID = deviceID }
        if cameToFront { onCameToFront(deviceID) }
    }

    func cameToFront(device: UUID?) {
        onCameToFront(device)
    }

    /// Marks a companion in the foreground as just used.
    func used(connectionID: UUID) {
        guard let companion = companions[connectionID] else { return }
        companions[connectionID]?.usedAt = .now
        lastCompanionID = companion.deviceID
    }

    func remove(connectionID: UUID) {
        companions[connectionID] = nil
    }

    enum Destination: Equatable {
        case mac
        case push(UUID, PushRegistration)
    }

    func destination(for taskID: String, pushDevices: [PairedDevice]) -> Destination? {
        destination(for: taskID, pushDevices: pushDevices, macInFront: NSApplication.shared.isActive, macUsedAt: macUsedAt)
    }

    func destination(
        for taskID: String, pushDevices: [PairedDevice], macInFront: Bool, macUsedAt: Date?
    ) -> Destination? {
        guard isMainTask(taskID) else { return nil }
        let companion = companions.values.max { $0.usedAt < $1.usedAt }
        let foregroundMacInput = macInFront ? macUsedAt : nil
        let macDestination: Destination? = foregroundMacInput != nil && macTaskID == taskID ? nil : .mac
        if let companion, companion.usedAt > (foregroundMacInput ?? .distantPast) {
            guard companion.taskID != taskID else { return nil }
            if let push = pushDevices.first(where: { $0.id == companion.deviceID })?.push {
                return .push(companion.deviceID, push)
            }
            return macDestination
        }
        if macUsedAt != nil { return macDestination }

        // After a restart or unpairing, use the latest connection we know about.
        let devices = pushDevices.filter { $0.push != nil }
        let device = devices.first { $0.id == lastCompanionID } ?? devices.max {
            ($0.lastConnectedAt ?? $0.pairedAt) < ($1.lastConnectedAt ?? $1.pairedAt)
        }
        guard let device, let push = device.push else { return .mac }
        return .push(device.id, push)
    }

    /// How long the Mac goes without input before it stops counting as in use,
    /// so a Mac left unlocked with Diffs in front doesn't keep every alert.
    private static let macIdleTimeout: Duration = .seconds(5 * 60)

    /// When the Mac last had keyboard or pointer input, in any app,
    /// while the screen is unlocked and that input is recent.
    private var macUsedAt: Date? {
        guard !isScreenLocked,
              let anyInput = CGEventType(rawValue: ~0) else { return nil }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        guard .seconds(idle) < Self.macIdleTimeout else { return nil }
        return .now - idle
    }

    /// Diffs stays the active app while the screen is locked.
    private var isScreenLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool == true
    }
}
