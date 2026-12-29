import Foundation

/// A configured AVD keeps its identity across boots. ADB assigns a new transport
/// each time, so an old tab cannot send commands to a device reusing its port.
struct AndroidSDK {
    let root: String
    var adb: String { root + "/platform-tools/adb" }
    var emulator: String { root + "/emulator/emulator" }

    static var installed: Self? {
        let env = ProcessInfo.processInfo.environment
        let roots = [env["ANDROID_HOME"], env["ANDROID_SDK_ROOT"],
                     FileManager.default.homeDirectoryForCurrentUser.path + "/Library/Android/sdk",
                     "/opt/homebrew/share/android-commandlinetools", "/usr/local/share/android-commandlinetools"]
        return roots.compactMap { $0 }.map(Self.init(root:)).first {
            FileManager.default.isExecutableFile(atPath: $0.adb) && FileManager.default.isExecutableFile(atPath: $0.emulator)
        }
    }

    /// Every configured virtual device, with its connection while it runs.
    func devices() async throws -> [(device: SimulatorDevice, connection: AndroidConnection?)] {
        let output = try await IntegrationProcess.run(emulator, arguments: ["-list-avds"])
        let names = String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline)
            .map(String.init).filter { $0.wholeMatch(of: #/[a-zA-Z0-9_.-]+/#) != nil }
        guard !names.isEmpty else { return [] }
        let running = try await runningDevices()
        return names.map { (SimulatorDevice(avd: $0, isRunning: running[$0] != nil), running[$0]) }
    }

    func runningDevices() async throws -> [String: AndroidConnection] {
        let output = try await IntegrationProcess.run(adb, arguments: ["devices", "-l"])
        var running: [String: AndroidConnection] = [:]
        for line in String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count > 2, parts[0].wholeMatch(of: #/emulator-[0-9]+/#) != nil, parts[1] == "device",
                  let field = parts.first(where: { $0.hasPrefix("transport_id:") }),
                  let transport = Int(field.dropFirst("transport_id:".count)) else { continue }
            let serial = String(parts[0])
            let connection = AndroidConnection(adb: adb, serial: serial, transport: transport)
            let name = try await connection.avdName()
            running[name] = connection
        }
        return running
    }

    func boot(_ name: String) async throws -> AndroidConnection {
        if let existing = try await runningDevices()[name] { return existing }
        let process = Process()
        process.executableURL = URL(filePath: emulator)
        process.arguments = ["-avd", name, "-no-window", "-no-boot-anim"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        // The AVD outlives its tab. Only an explicit shutdown should stop it.
        for _ in 0..<120 {
            try await Task.sleep(for: .seconds(1))
            if let connection = try await runningDevices()[name] { return connection }
            if !process.isRunning {
                throw SimulatorError("Android Emulator exited. Check \(name) in Android Studio’s Device Manager.")
            }
        }
        throw SimulatorError("ADB hasn't found \(name) after two minutes.")
    }
}

nonisolated struct AndroidConnection: Hashable, Sendable {
    let adb: String
    let serial: String
    let transport: Int
    var target: [String] { ["-t", String(transport)] }

    @discardableResult
    func run(_ arguments: [String], timeout: Duration = .seconds(15)) async throws -> String {
        let data = try await IntegrationProcess.run(adb, arguments: target + arguments, timeout: timeout)
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The emulator console requires a serial rather than a transport ID.
    func avdName() async throws -> String {
        let data = try await IntegrationProcess.run(adb, arguments: ["-s", serial, "emu", "avd", "name"], timeout: .seconds(3))
        guard let name = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).first,
              name.wholeMatch(of: #/[a-zA-Z0-9_.-]+/#) != nil else {
            throw SimulatorError("Couldn't identify the AVD for \(serial).")
        }
        return String(name)
    }

    func shutdown(avd: String) async throws {
        guard try await avdName() == avd else { throw SimulatorError("The emulator changed. List simulators again.") }
        _ = try await IntegrationProcess.run(adb, arguments: ["-s", serial, "emu", "kill"])
    }

    /// ADB passes the remote command to a shell, even when invoked with argv.
    func shell(_ arguments: String...) async throws -> String {
        let command = arguments.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        return try await run(["shell", command])
    }
}
