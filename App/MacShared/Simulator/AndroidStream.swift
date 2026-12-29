import CoreVideo
import CryptoKit
import Foundation
import Network

/// One scrcpy server in one emulator. Only the Android jar is needed. No
/// desktop scrcpy, Node runtime or persistent installation in the guest.
final class AndroidStream {
    private let device: AndroidConnection
    private var server: Process?
    private var video: NWConnection?
    private var control: NWConnection?
    private var forwarding: String?
    private var pending = 0
    private(set) var closed = false

    init(device: AndroidConnection) { self.device = device }

    private static func helper() async throws -> URL {
        // Keep the protocol and server at the same release.
        let name = "scrcpy-server-v4.0"
        let digest = "84924bd564a1eb6089c872c7521f968058977f91f5ff02514a8c74aff3210f3a"
        let directory = URL.cachesDirectory.appending(path: "Diffs/Android")
        let file = directory.appending(path: name)
        func valid(_ data: Data) -> Bool {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == digest
        }
        if let data = try? Data(contentsOf: file), valid(data) { return file }
        let url = URL(string: "https://github.com/Genymobile/scrcpy/releases/download/v4.0/" + name)!
        let (data, _) = try await URLSession.shared.data(from: url)
        guard valid(data) else { throw SimulatorError("Couldn't verify the scrcpy 4.0 download from GitHub.") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        return file
    }

    func run(frame: @escaping @Sendable (CVPixelBuffer) -> Void) async throws {
        defer { close() }
        let jar = try await Self.helper()
        try Task.checkCancellation()
        let id = String(format: "%08x", Int32.random(in: 1...Int32.max))
        let remote = "/data/local/tmp/diffs-\(id).jar"
        try await device.run(["push", jar.path, remote])
        let port = try await device.run(["forward", "tcp:0", "localabstract:scrcpy_\(id)"])
        guard let port = NWEndpoint.Port(port) else { throw SimulatorError("ADB couldn't forward the Android display.") }
        forwarding = "tcp:\(port.rawValue)"
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(filePath: device.adb)
        process.arguments = device.target + ["shell", "CLASSPATH=\(remote)", "app_process", "/", "com.genymobile.scrcpy.Server",
            "4.0", "scid=\(id)", "tunnel_forward=true", "audio=false", "send_device_meta=false",
            "clipboard_autosync=false", "max_fps=60"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        server = process

        // ADB accepts connections even before app_process has bound its
        // socket. scrcpy sends a dummy byte on the first working one.
        for _ in 0..<100 {
            try Task.checkCancellation()
            guard process.isRunning else { break }
            let socket = Self.socket(port)
            video = socket
            if let hello = try? await socket.readExactly(1), hello.first == 0 {
                control = Self.socket(port)
                guard try await socket.readExactly(4) == Data("h264".utf8) else {
                    throw SimulatorError("Android couldn't start its H.264 encoder.")
                }
                // Both sockets are connected. Remove the listener immediately so a
                // crash or a Mac restart cannot leave a stale forwarding rule.
                if let forwarding {
                    try await device.run(["forward", "--remove", forwarding])
                    self.forwarding = nil
                }
                let reader = AndroidVideo()
                try await reader.read(socket, frame: frame)
                return
            }
            socket.cancel()
            try await Task.sleep(for: .milliseconds(75))
        }
        throw SimulatorError("Couldn't connect to scrcpy on \(device.serial).")
    }

    private static func socket(_ port: NWEndpoint.Port) -> NWConnection {
        let socket = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        socket.start(queue: .global(qos: .userInteractive))
        return socket
    }

    func send(_ message: Data) {
        guard let control else { return }
        pending += 1
        control.send(content: message, completion: .contentProcessed { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pending -= 1
                if error != nil { self.close() }
            }
        })
    }

    func flush() async {
        while pending > 0, !closed, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func close() {
        closed = true
        video?.cancel()
        control?.cancel()
        control = nil
        if let server, server.isRunning { server.terminate() }
        server = nil
        if let forwarding {
            self.forwarding = nil
            Task { [device] in try? await device.run(["forward", "--remove", forwarding]) }
        }
    }
}
