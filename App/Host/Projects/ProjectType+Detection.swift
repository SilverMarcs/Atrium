import Foundation

extension ProjectType {
    /// Detect the project type by scanning for marker files at the given URL.
    /// Checks are ordered by specificity — more specific markers win.
    static func detect(at url: URL) -> ProjectType {
        let fm = FileManager.default
        let path = url.path

        func exists(_ name: String) -> Bool {
            fm.fileExists(atPath: (path as NSString).appendingPathComponent(name))
        }

        func hasExtension(_ ext: String) -> Bool {
            guard let contents = try? fm.contentsOfDirectory(atPath: path) else { return false }
            return contents.contains { ($0 as NSString).pathExtension == ext }
        }

        func dependsOn(_ package: String) -> Bool {
            guard let data = fm.contents(atPath: (path as NSString).appendingPathComponent("package.json")),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let deps = json["dependencies"] as? [String: Any] else { return false }
            return deps[package] != nil
        }

        if hasExtension("xcodeproj") || hasExtension("xcworkspace") || exists("Package.swift") {
            return .swiftPackage
        }

        // Next.js (check before generic React)
        if exists("next.config.js") || exists("next.config.mjs") || exists("next.config.ts") {
            return .nextjs
        }

        if exists("app.json") || exists("app.config.js") || exists("app.config.ts") {
            if exists("expo") || exists(".expo") || dependsOn("expo") {
                return .expo
            }
        }

        // React Native (has react-native in deps but not Expo)
        if dependsOn("react-native") {
            return .reactNative
        }

        if exists("pubspec.yaml") {
            return .flutter
        }

        if exists("Cargo.toml") {
            return .rust
        }

        if exists("go.mod") {
            return .go
        }

        if exists("build.gradle") || exists("build.gradle.kts") {
            if exists("app/src/main/AndroidManifest.xml") {
                return .android
            }
        }

        if exists("Gemfile") {
            return .ruby
        }

        if exists("pyproject.toml") || exists("requirements.txt") || exists("setup.py") || exists("Pipfile") {
            return .python
        }

        if exists("Dockerfile") || exists("docker-compose.yml") || exists("docker-compose.yaml") || exists("compose.yml") {
            return .docker
        }

        // TypeScript (check before generic Node)
        if exists("tsconfig.json") {
            return dependsOn("react") ? .react : .typescript
        }

        if exists("package.json") {
            return dependsOn("react") ? .react : .nodejs
        }

        if exists(".git") {
            return .git
        }

        return .unknown
    }
}
