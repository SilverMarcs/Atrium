import Foundation

@main
enum NotificationRoutingTests {
    @MainActor
    static func main() {
        let routing = NotificationRouting.shared
        let phone = PairedDevice(id: UUID(), name: "Phone", tokenHash: "", pairedAt: .distantPast,
                                 push: PushRegistration(token: "phone", environment: .production))
        let pad = PairedDevice(id: UUID(), name: "iPad", tokenHash: "", pairedAt: .distantPast,
                               lastConnectedAt: .now, push: PushRegistration(token: "pad", environment: .production))
        var devices = [phone, pad]
        routing.isMainTask = { $0 != "child" }
        routing.macTaskID = "chat"
        func route(_ task: String = "chat", front: Bool = false, input: Date? = nil) -> NotificationRouting.Destination? {
            routing.destination(for: task, pushDevices: devices, macInFront: front, macUsedAt: input)
        }

        // No foreground companion. Only a foreground Mac can be showing the chat.
        precondition(route() == .push(pad.id, pad.push!))
        precondition(route(input: .now) == .mac)
        precondition(route(front: true, input: .now) == nil)
        precondition(route(front: true) == .push(pad.id, pad.push!))
        precondition(route("child") == nil)

        let connection = UUID()
        routing.update(ClientActivity(isActive: true, taskID: "other"), deviceID: phone.id, connectionID: connection)
        precondition(route("other", input: .now) == nil)
        precondition(route(input: .now) == .push(phone.id, phone.push!))
        precondition(route(front: true, input: .distantPast) == .push(phone.id, phone.push!))
        precondition(route("other", front: true, input: .distantFuture) == .mac)

        // Once Mac delivery starts, idle or a newer companion must not lose
        // the alert. Opening the chat on either device still suppresses it.
        devices = []
        precondition(route() == .mac)
        precondition(route("other") == nil)
        precondition(route(front: true, input: .distantPast) == nil)
        precondition(route("unseen", front: true, input: .distantPast) == .mac)
        devices = [phone, pad]

        let second = UUID()
        routing.update(ClientActivity(isActive: true, taskID: nil), deviceID: pad.id, connectionID: second)
        precondition(route() == .push(pad.id, pad.push!))
        routing.used(connectionID: connection)
        precondition(route() == .push(phone.id, phone.push!))
        routing.remove(connectionID: second)

        // Foreground use beats a newer connection, even after the app backgrounds.
        routing.update(ClientActivity(isActive: false, taskID: "other"), deviceID: phone.id, connectionID: connection)
        precondition(route("other") == .push(phone.id, phone.push!))
        precondition(route(input: .now) == .mac)
        routing.update(ClientActivity(isActive: true, taskID: nil), deviceID: phone.id, connectionID: connection)
        routing.remove(connectionID: connection)
        precondition(route() == .push(phone.id, phone.push!))
        var unregistered = phone
        unregistered.push = nil
        devices = [unregistered, pad]
        precondition(route() == .push(pad.id, pad.push!))
        devices = []
        precondition(route() == .mac)
        print("Notification routing tests passed")
    }
}
