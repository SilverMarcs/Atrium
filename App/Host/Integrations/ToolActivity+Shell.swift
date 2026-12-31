nonisolated extension ToolActivity {
    /// What a shell script mostly does: the strongest kind among the commands
    /// it runs, so a build after a `cd`, or a search piped to `head`, reads as
    /// one. A file it writes with `cat > file` or `tee` is often a script for
    /// the next command to run, so it's an edit only beside reads and searches,
    /// while code from a heredoc that writes files, as agents' Python
    /// replacements do, is one beside any command. Only its start is read:
    /// past that, a script is mostly data it carries.
    init(shellScript script: String) {
        let script = script.utf8.count > 8192 ? String(decoding: script.utf8.prefix(8192), as: UTF8.self) : script
        let commands = AgentShellCommand.commands(in: script)
        let kind = commands.compactMap(Self.init(shellCommand:)).max { Self.order($0) < Self.order($1) }
        let rank = kind.map(Self.order) ?? -1
        let writesText = rank < Self.order(.command) && commands.contains(where: Self.writesFile)
        let runsWritingCode = rank < Self.order(.edit) && script.contains("<<")
            && [".write(", "write_text(", "writeFileSync("].contains(where: script.contains)
        self = writesText || runsWritingCode ? .edit : kind ?? .command
    }

    /// Kinds from weakest to strongest. Reading or searching is how most
    /// scripts start, and a build or test is what they're run for.
    private static func order(_ kind: Self) -> Int {
        [.read, .search, .wait, .command, .browse, .simulator, .edit, .git, .install, .build, .test].firstIndex(of: kind) ?? 3
    }

    /// What one command does, or nil for one that only sets up the others,
    /// such as `cd`, `export` or `mkdir`.
    private init?(shellCommand: ArraySlice<String>) {
        var words = shellCommand
        // Runners whose command comes after them.
        while let first = words.first {
            let next = words.dropFirst().first
            if ["npx", "bunx", "xcrun"].contains(first) {
                words = words.dropFirst()
            } else if first == "xcslot" {
                words = words.dropFirst(next == "run" ? 2 : 1)
                if words.first == "--" { words = words.dropFirst() }
            } else if first == "xargs" {
                // Its options, some with a value, come before the command.
                words = words.dropFirst()
                while let option = words.first, option.hasPrefix("-") {
                    words = words.dropFirst(["-I", "-n", "-P", "-L", "-J", "-E", "-s", "-d"].contains(option) ? 2 : 1)
                }
            } else if ["uv", "poetry", "pipenv"].contains(first) && next == "run" || first == "bundle" && next == "exec"
                        || ["npm", "pnpm", "yarn", "bun"].contains(first) && ["exec", "x", "dlx"].contains(next) {
                words = words.dropFirst(2)
            } else {
                break
            }
        }
        guard let first = words.first else { return nil }
        let program = first.split(separator: "/").last.map(String.init) ?? first
        let arguments = Array(words.dropFirst())
        let subcommand = arguments.first { !$0.hasPrefix("-") }
        if Self.neutral.contains(program) || program.hasPrefix("-") || program.hasPrefix(">") || program.hasPrefix("<")
            || program.allSatisfy({ $0.isNumber || $0 == "$" }) || ["echo", "printf", "print", "tee"].contains(program) {
            return nil
        }
        switch program {
        case "sed", "awk", "gawk":
            let inPlace = arguments.contains { $0.hasPrefix("--in-place") || $0.hasPrefix("-i") && program == "sed" }
                || arguments.contains("inplace")
            self = inPlace ? .edit : .read
        case "perl":
            // `-i`, alone or among single-letter switches as in `-pi`, but not inside `-M` or `-I`.
            let inPlace = arguments.contains { word in
                word.hasPrefix("-") && !word.hasPrefix("--") && word.prefix { $0 != "M" && $0 != "I" }.contains("i")
            }
            self = inPlace ? .edit : .command
        case "git":
            guard let rest = AgentShellCommand.gitSubcommand(words), let action = rest.first else { self = .git; return }
            let isBare = !rest.dropFirst().contains { !$0.hasPrefix("-") }
            if Self.gitReads.contains(action) || isBare && ["branch", "remote", "config"].contains(action)
                || rest.dropFirst().first == "list" && ["worktree", "stash"].contains(action) {
                self = .read
            } else {
                self = action == "grep" ? .search : action == "apply" ? .edit : .git
            }
        case "gh":
            self = arguments.prefix(2) == ["run", "watch"] || arguments.contains("--watch") ? .wait : .git
        case "xcodebuild":
            if arguments.contains(where: { ["test", "test-without-building"].contains($0) }) {
                self = .test
            } else if arguments.contains(where: { ["-list", "-showBuildSettings", "-version", "-showsdks"].contains($0) }) {
                self = .read
            } else {
                self = .build
            }
        case "swift":
            self = switch subcommand {
            case "build": .build
            case "test": .test
            case "package": .install
            default: .command
            }
        case "cargo":
            self = switch subcommand {
            case "build", "b", "check", "c": .build
            case "test", "t", "nextest", "clippy", "fmt": .test
            case "add", "install", "fetch", "update": .install
            default: .command
            }
        case "go":
            self = switch subcommand {
            case "build": .build
            case "test", "vet": .test
            case "get", "install", "mod": .install
            default: .command
            }
        case "gradle", "gradlew":
            let checks = arguments.contains { task in ["test", "check", "lint"].contains { task.lowercased().contains($0) } }
            self = checks ? .test : .build
        case "npm", "pnpm", "yarn", "bun":
            self = Self(packageManager: program, arguments: arguments)
        case "python", "python3", "node", "bash", "sh", "zsh", "ruby":
            if ["sh", "bash", "zsh"].contains(program), let index = arguments.firstIndex(where: { ["-c", "-lc", "-ec"].contains($0) }),
               index + 1 < arguments.count {
                self = Self(shellScript: arguments[index + 1])
            } else if program.hasPrefix("python"), let index = arguments.firstIndex(of: "-m"), index + 1 < arguments.count {
                self = switch arguments[index + 1] {
                case "pytest", "unittest", "mypy", "ruff": .test
                case "pip": .install
                default: .command
                }
            } else if arguments.contains(where: { ["-c", "-e", "-"].contains($0) }) {
                // The code comes inline, not from a script named for what it does.
                self = .command
            } else {
                self = Self(scriptName: subcommand) ?? .command
            }
        case "pip", "pip3", "pipx", "brew", "pod", "gem", "apt", "apt-get":
            self = ["install", "upgrade", "reinstall", "update", "add", "tap"].contains(subcommand ?? "") ? .install : .command
        case "uv", "poetry", "bundle":
            self = ["pip", "add", "sync", "install", "lock"].contains(subcommand ?? "") ? .install : .command
        case "tsc":
            self = arguments.contains("--noEmit") ? .test : .build
        case "vite", "next", "nuxt", "astro", "parcel", "rollup", "webpack", "esbuild", "turbo", "docker", "podman":
            self = switch subcommand {
            case "build": .build
            case "test", "lint": .test
            default: .command
            }
        case "playwright", "cypress":
            self = subcommand == "test" || subcommand == "run" ? .test : .command
        default:
            self = Self.kinds[program] ?? Self(scriptName: first) ?? .command
        }
    }

    /// A package manager's command or script, named by what it runs, as `npm run build` or `pnpm lint` are.
    private init(packageManager program: String, arguments: [String]) {
        let words = arguments.filter { !$0.hasPrefix("-") }
        guard let subcommand = words.first else {
            self = program == "yarn" || program == "bun" ? .install : .command
            return
        }
        switch subcommand {
        case "install", "i", "ci", "add", "remove", "rm", "uninstall", "update", "up", "upgrade": self = .install
        case "test", "t": self = .test
        default:
            let script = ["run", "run-script"].contains(subcommand) ? words.dropFirst().first : subcommand
            self = Self(scriptName: script) ?? .command
        }
    }

    /// A script named for testing or building, as `./scripts/build.sh` or `typecheck` are.
    private init?(scriptName name: String?) {
        let words = (name?.split(separator: "/").last ?? "").lowercased().split { !$0.isLetter && !$0.isNumber }
        if words.contains(where: { ["test", "tests", "e2e", "lint", "typecheck", "check", "verify"].contains($0) }) {
            self = .test
        } else if words.contains(where: { ["build", "compile", "bundle", "archive"].contains($0) }) {
            self = .build
        } else {
            return nil
        }
    }

    /// Whether a command writes a file of text it carries, as `cat > notes.md`
    /// or `tee notes.md` do, rather than `2>&1` or `> /dev/null`.
    private static func writesFile(_ words: ArraySlice<String>) -> Bool {
        guard let program = words.first, ["cat", "tee", "echo", "printf", "print"].contains(program) else { return false }
        let arguments = Array(words.dropFirst())
        if program == "tee" { return arguments.contains { !$0.hasPrefix("-") } }
        for (index, word) in arguments.enumerated() {
            var target: String?
            if word == ">" || word == ">>" || word == "1>" {
                target = arguments.indices.contains(index + 1) ? arguments[index + 1] : nil
            } else if word.hasPrefix(">") || word.hasPrefix("1>") {
                let path = word.drop { $0 == "1" || $0 == ">" }
                if !path.isEmpty, !path.hasPrefix("&") { target = String(path) }
            }
            if let target, target != "/dev/null" { return true }
        }
        return false
    }

    /// Commands that only set up or report on the others.
    private static let neutral: Set = [
        "cd", "pushd", "popd", "export", "set", "setopt", "unsetopt", "unset", "local", "declare", "typeset", "readonly",
        "source", ".", "mkdir", "mktemp", "umask", "true", "false", "pwd", "date", "which", "type", "test", "[", "[[", "]]",
        "trap", "shift", "read", "alias", "eval", "for", "select", "done", "fi", "esac", "case", "in", "exit", "return", "break",
        "continue", "let", ":", "whoami", "id", "hostname", "uname", "}", "ulimit", "caffeinate", "clear", "seq", "basename",
        "dirname", "realpath", "function",
    ]

    /// Git commands that only show the repository.
    private static let gitReads: Set = [
        "status", "diff", "show", "log", "blame", "ls-files", "ls-tree", "rev-parse", "rev-list", "describe", "shortlog",
        "reflog", "cat-file", "merge-base", "name-rev", "for-each-ref", "whatchanged",
    ]

    /// The other programs that read, search, edit, build, check, wait, browse or drive a simulator.
    private static let kinds: [String: Self] = {
        var kinds: [String: Self] = [:]
        for program in ["cat", "head", "tail", "less", "more", "bat", "nl", "wc", "stat", "file", "ls", "tree", "du", "xxd",
                        "hexdump", "od", "strings", "diff", "cmp", "jq", "yq", "plutil", "mdls", "readlink", "cut", "sort",
                        "uniq", "column", "defaults", "otool", "nm", "lipo", "codesign", "pbpaste", "md5", "shasum", "ps",
                        "pgrep", "lsof", "df"] {
            kinds[program] = .read
        }
        for program in ["grep", "egrep", "fgrep", "rg", "ag", "ack", "find", "fd", "mdfind", "locate"] { kinds[program] = .search }
        for program in ["mv", "cp", "rm", "rmdir", "touch", "ln", "chmod", "patch", "apply_patch", "ditto", "rsync", "truncate",
                        "trash", "unzip", "tar"] {
            kinds[program] = .edit
        }
        for program in ["swiftc", "make", "cmake", "ninja", "bazel", "bazelisk", "xcodegen", "tuist"] { kinds[program] = .build }
        for program in ["pytest", "py.test", "jest", "vitest", "mocha", "ava", "rspec", "phpunit", "ctest", "tox", "nox", "mypy",
                        "pyright", "ruff", "flake8", "pylint", "eslint", "prettier", "biome", "shellcheck", "swiftlint",
                        "swift-format", "ktlint", "detekt", "xctest"] {
            kinds[program] = .test
        }
        for program in ["sleep", "wait"] { kinds[program] = .wait }
        for program in ["curl", "wget", "http", "https", "xh", "lynx"] { kinds[program] = .browse }
        for program in ["simctl", "devicectl", "agent-sim", "simslim", "axe", "idb", "adb", "emulator"] { kinds[program] = .simulator }
        return kinds
    }()
}
