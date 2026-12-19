import SwiftUI

/// A command's output and what's typed into it, on whichever host the project is.
struct CommandConsoleView: View {
    let command: WireCommand
    let console: CommandConsole
    let project: Project
    let tab: CommandsTab
    @Environment(AppModel.self) private var app
    private let fontSize = CommandOutputTextView.fontSize

    var body: some View {
        VStack(spacing: 0) {
            CommandConsoleHeader(command: command)
            CommandOutputTextView(output: console.output, fontSize: fontSize) {
                project.openLink($0, from: command.directory, browse: app.browse(in: app.selectedTask))
            }
            Divider()
            CommandInputBar(command: command, console: console, tab: tab, fontSize: fontSize, project: project)
        }
        .onChange(of: command.taskID, initial: true) { _, taskID in
            if let taskID { project.host.activeTerminalByTask[taskID] = command.id }
        }
        .task(id: command.id) { await project.host.follow(console.topic) }
    }
}

/// Which command this is and how its latest run is going; what it can do
/// is in the toolbar.
private struct CommandConsoleHeader: View {
    let command: WireCommand

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(command.title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let status = command.status {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }
}

/// Types a reply into the running command, or runs a one-off script while it's
/// stopped. Arrow keys recall earlier scripts, or go to the program while it
/// runs and nothing is typed; Control-C and Control-D always go to it, and
/// the toolbar's Keys menu has the rest.
private struct CommandInputBar: View {
    let command: WireCommand
    @Bindable var console: CommandConsole
    let tab: CommandsTab
    let fontSize: Double
    let project: Project
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: command.isRunning ? "arrowshape.turn.up.left" : "chevron.right")
                .imageScale(.small)
                .foregroundStyle(.tertiary)
                .contentTransition(.symbolEffect(.replace))
            ZStack(alignment: .leading) {
                if console.draft.isEmpty {
                    // The inspector's foot names the checkout it runs in.
                    Text(command.isRunning ? "Reply" : "Run Command")
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                }
                TextField("", text: $console.draft)
                    .textFieldStyle(.plain)
                    .foregroundStyle(.secondary)
                    .focused($isFocused)
                    .onSubmit {
                        console.submit { project.run(command, script: $0) }
                        isFocused = true
                    }
                    .onKeyPress(phases: .down, action: handle)
            }
            .font(.system(size: fontSize, weight: .light, design: .monospaced))
        }
        // A terminal just opened takes the keyboard, to type a command in.
        .onChange(of: tab.focusesInput == command.id, initial: true) { _, focuses in
            guard focuses else { return }
            isFocused = true
            tab.focusesInput = nil
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        if press.modifiers == .control, command.isRunning {
            switch press.key.character {
            case "c", "\u{03}": console.press(.interrupt)
            case "d", "\u{04}": console.press(.endOfInput)
            default: return .ignored
            }
            return .handled
        }
        guard press.modifiers.isEmpty, press.key == .upArrow || press.key == .downArrow else { return .ignored }
        let isUp = press.key == .upArrow
        if command.isRunning {
            guard console.draft.isEmpty else { return .ignored }
            console.press(isUp ? .up : .down)
        } else if isUp {
            console.recallPrevious()
        } else {
            console.recallNext()
        }
        return .handled
    }
}
