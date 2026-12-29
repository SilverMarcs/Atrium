nonisolated extension ToolActivity {
    init(tool: String?, otherwise: Self = .tool) {
        switch tool {
        case "Read", "view_file", "read_file": self = .read
        case "fileChange", "Edit", "MultiEdit", "Write", "edit_file", "write_file",
             "replace_file_content", "multi_replace_file_content", "write_to_file": self = .edit
        case "Grep", "Glob", "grep_search", "find_by_name": self = .search
        case "webSearch", "WebSearch", "search_web": self = .web
        case "imageView", "view_image": self = .image
        case "subAgentActivity", "collabAgentToolCall", "Agent", "Task": self = .agent
        case "commandExecution", "Bash", "BashOutput", "run_command": self = .command
        default: self = otherwise
        }
    }
}
