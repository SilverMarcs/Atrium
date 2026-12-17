import SwiftUI

struct T3DevicesView: View {
    let stream: T3Stream
    @State private var state: T3DeviceList?
    @State private var busy = false

    var body: some View {
        Group {
            if !stream.target.isEmpty {
                VStack(spacing: 0) {
                    HStack {
                        Button("Home", systemImage: "house") { stream.command("home") }
                        Button("Rotate", systemImage: "rotate.right") { stream.command("rotate") }
                    }.padding(8)
                    T3StreamView(stream: stream)
                }
            } else if busy {
                ProgressView("Connecting to T3 devices…")
            } else {
                VStack {
                    if let message = stream.failure ?? state?.hostStatusDetail {
                        Text(message).textSelection(.enabled)
                    }
                    if state?.onboardingCompleted == false {
                        Text("Enable devices in T3 Code to use its simulator tools.")
                        T3WorkspaceButton(backend: stream.backend)
                    }
                    List(state?.devices ?? [], id: \.key) { device in
                        Button {
                            Task { await open(device) }
                        } label: {
                            Label(device.name + " " + device.version, systemImage: device.booted ? "play.circle" : "iphone")
                        }
                        .buttonStyle(.plain)
                    }
                    Button("Refresh Devices") { Task { await refresh() } }
                }.padding()
            }
        }
        .task {
            if stream.target.isEmpty { await refresh() }
        }
    }

    private func refresh() async {
        busy = true
        defer { busy = false }
        let result: T3DeviceList? = await stream.request("device.list", [:])
        state = result
        if let session = result?.sessions.first(where: { $0.threadId == stream.threadID }) {
            attach(session)
        }
    }

    private func open(_ device: T3Device) async {
        busy = true
        defer { busy = false }
        let request = ["deviceId": device.id, "hostId": device.hostId, "threadId": stream.threadID, "platform": device.platform]
        if let session: T3DeviceSession = await stream.request("device.open", request) {
            attach(session)
        }
    }

    private func attach(_ session: T3DeviceSession) {
        stream.attach(["threadId": stream.threadID, "hostId": session.hostId,
                       "deviceId": session.deviceId, "platform": session.platform])
    }
}

private extension T3Device {
    var key: String { hostId + "/" + id }
}
