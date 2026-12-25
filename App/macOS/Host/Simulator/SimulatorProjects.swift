import Foundation

/// Whether a project holds an app that runs in a simulator, so the
/// + offers simulator tabs in its chats: an Xcode project with an iOS,
/// visionOS, tvOS or watchOS target (a Mac-only one doesn't count), a Tuist
/// or XcodeGen project for one of those, an Android app, or an Expo or React Native app.
/// Flutter, Capacitor and Kotlin Multiplatform apps count through the
/// Xcode project in their `ios` or `iosApp` folder.
nonisolated enum SimulatorProjects {
    /// Looks through each folder and two levels below it.
    static func runInSimulator(folders: [String]) -> Bool {
        folders.contains { folder in
            hasSimulatorApp(in: URL(fileURLWithPath: folder, isDirectory: true), depth: 0)
        }
    }

    private static let maxDepth = 2
    /// Folders that hold dependencies or build products, not the project's own targets.
    private static let skipped: Set<String> = [
        "node_modules", "Pods", "Carthage", "DerivedData", "build", "dist", "vendor",
    ]
    private static let simulatorSDKs = ["iphoneos", "xros", "appletvos", "watchos"]

    private static func hasSimulatorApp(in folder: URL, depth: Int) -> Bool {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles
        ) else { return false }

        for entry in entries {
            switch entry.lastPathComponent {
            case let name where name.hasSuffix(".xcodeproj"):
                if xcodeProjectTargetsSimulator(entry) { return true }
            case "Project.swift":
                if tuistProjectTargetsSimulator(entry) { return true }
            case "project.yml":
                if xcodeGenProjectTargetsSimulator(entry) { return true }
            case "build.gradle", "build.gradle.kts":
                if FileManager.default.fileExists(atPath: folder.appending(path: "src/main/AndroidManifest.xml").path),
                   let gradle = read(entry), gradle.contains("android.application") {
                    return true
                }
                if FileManager.default.fileExists(atPath: folder.appending(path: "app/src/main/AndroidManifest.xml").path) { return true }
            case "package.json":
                if isMobileJavaScriptApp(entry) { return true }
            default:
                continue
            }
        }

        guard depth < maxDepth else { return false }
        return entries.contains { entry in
            let name = entry.lastPathComponent
            guard !skipped.contains(name), !name.hasSuffix(".xcodeproj"), !name.hasSuffix(".xcworkspace"),
                  (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            else { return false }
            return hasSimulatorApp(in: entry, depth: depth + 1)
        }
    }

    /// A target builds for a simulator platform: `SDKROOT = iphoneos`, or a
    /// multiplatform target's `SUPPORTED_PLATFORMS` naming one.
    private static func xcodeProjectTargetsSimulator(_ project: URL) -> Bool {
        guard let text = read(project.appendingPathComponent("project.pbxproj")) else { return false }
        return text.split(separator: "\n").contains { line in
            let line = line.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("SDKROOT") || line.hasPrefix("SUPPORTED_PLATFORMS") else { return false }
            return simulatorSDKs.contains { line.contains($0) }
        }
    }

    /// Tuist names destinations or platforms such as `.iOS` or `.iPhone`.
    private static func tuistProjectTargetsSimulator(_ manifest: URL) -> Bool {
        guard let text = read(manifest) else { return false }
        return text.contains(#/\.(iOS|iPhone|iPad|visionOS|appleVision|tvOS|appleTv|watchOS|appleWatch)\b/#)
    }

    /// XcodeGen names a target's `platform` or `supportedDestinations`.
    private static func xcodeGenProjectTargetsSimulator(_ spec: URL) -> Bool {
        guard let text = read(spec) else { return false }
        return text.split(separator: "\n").contains { line in
            (line.contains("platform") || line.contains("Destinations")) && line.contains(#/\b(iOS|tvOS|watchOS|visionOS)\b/#)
        }
    }

    /// An Expo app runs in a simulator before it has an `ios` folder; a React
    /// Native one may keep its Xcode project deeper than the search goes.
    private static func isMobileJavaScriptApp(_ manifest: URL) -> Bool {
        guard let data = try? Data(contentsOf: manifest),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        let dependencies = ["dependencies", "devDependencies"].flatMap { Array((json[$0] as? [String: Any] ?? [:]).keys) }
        return dependencies.contains { $0 == "expo" || $0 == "react-native" || $0 == "@capacitor/ios" || $0 == "@capacitor/android" }
    }

    private static func read(_ file: URL) -> String? {
        try? String(contentsOf: file, encoding: .utf8)
    }
}
