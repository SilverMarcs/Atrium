nonisolated extension ToolActivity {
    /// A tool by its name: Claude's, Codex's item types, Antigravity's and Grok's,
    /// or an MCP tool's, as `mcp__server__tool` or `server/tool`.
    init(tool: String?, otherwise: Self = .tool) {
        switch tool {
        case "Read", "view_file", "read_file", "LS", "list_dir", "NotebookRead", "Skill": self = .read
        case "fileChange", "Edit", "MultiEdit", "Write", "NotebookEdit", "edit_file", "write_file",
             "replace_file_content", "multi_replace_file_content", "write_to_file", "write", "search_replace", "delete": self = .edit
        case "Grep", "Glob", "grep_search", "find_by_name", "ToolSearch", "grep", "glob", "search_tool": self = .search
        case "webSearch", "WebSearch", "search_web", "web_search": self = .web
        case "WebFetch", "read_url_content", "browser_subagent", "web_fetch": self = .browse
        case "imageView", "view_image": self = .image
        case "subAgentActivity", "collabAgentToolCall", "Agent", "Task", "SendMessage", "spawn_subagent", "send_subagent_message": self = .agent
        case "commandExecution", "Bash", "BashOutput", "run_command", "run_terminal_command": self = .command
        case "Monitor", "TaskOutput", "ScheduleWakeup", "command_status", "get_command_or_subagent_output", "wait_commands_or_subagents": self = .wait
        case "plan", "TodoWrite", "TaskCreate", "TaskUpdate", "TaskList", "TaskGet", "EnterPlanMode", "ExitPlanMode",
             "update_plan", "task_boundary", "todo_write", "enter_plan_mode", "exit_plan_mode": self = .plan
        case "EnterWorktree", "ExitWorktree": self = .git
        case let tool?:
            self = Self.mcpTool(tool).flatMap { Self(server: $0.server, tool: $0.tool) } ?? otherwise
        case nil: self = otherwise
        }
    }

    /// A tool by its name and input, which says what a shell command does,
    /// as a script or as Codex's arguments.
    init(tool: String?, input: Any?, otherwise: Self = .tool) {
        self.init(tool: tool, otherwise: otherwise)
        let input = input as? [String: Any]
        guard self == .command, let command = input?["command"] ?? input?["CommandLine"] else { return }
        if let script = command as? String ?? (command as? [String]).map(AgentShellCommand.script(arguments:)) {
            self.init(shellScript: script)
        }
    }

    /// An MCP tool, which says what it is by its name, or its server's.
    private init?(server: String?, tool: String) {
        let server = server?.lowercased() ?? ""
        let tool = tool.lowercased()
        if tool.hasPrefix("simulator_") || tool.hasPrefix("android_") || server.contains("simulator") {
            self = .simulator
        } else if tool.hasPrefix("browser_") || ["browser", "chrome", "playwright"].contains(where: server.contains) {
            self = .browse
        } else if ["computer", "puppet"].contains(where: server.contains) {
            self = .computer
        } else if server == ToolServer.name, ["start_session", "send_prompt", "read_session", "list_sessions", "fork_session",
                                               "stop_session", "update_session", "respond"].contains(tool) {
            self = .agent
        } else if ["view_image", "video_view"].contains(where: tool.contains) {
            self = .image
        } else {
            return nil
        }
    }

    /// An MCP tool's server and name, as Claude (`mcp__server__tool`), Codex
    /// (`server/tool`) and, for Diffs' own, Antigravity (`mcp_diffs_tool`) name it.
    private static func mcpTool(_ name: String) -> (server: String?, tool: String)? {
        if name.hasPrefix("mcp__") {
            let parts = name.dropFirst(5).split(separator: "__", maxSplits: 1)
            return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
        }
        if name.hasPrefix("mcp_\(ToolServer.name)_") { return (ToolServer.name, String(name.dropFirst(5 + ToolServer.name.count))) }
        let parts = name.split(separator: "/", maxSplits: 1)
        return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
    }
}
