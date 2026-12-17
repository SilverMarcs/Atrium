import SwiftUI

/// The task context menu shared by the Mac sidebar and the companion. Rename
/// and delete are passed to `perform` like any action; callers confirm them.
struct TaskContextMenu: View {
    let state: TaskMenuState
    let presets: [SnoozePreset]
    let perform: (TaskMenuAction) -> Void

    var body: some View {
        TaskActionButton(action: state.settleAction, state: state, perform: perform)
        if let snoozeAction = state.snoozeAction {
            if case .snooze = snoozeAction {
                Menu(snoozeAction.title, systemImage: snoozeAction.systemImage) {
                    snoozeButtons(presets)
                }
                .disabled(!state.allowed.allows(snoozeAction))
            } else {
                TaskActionButton(action: snoozeAction, state: state, perform: perform)
            }
        }

        Divider()

        TaskActionButton(action: .fork, state: state, perform: perform)

        Divider()

        TaskActionButton(action: .rename, state: state, perform: perform)
        TaskActionButton(action: state.readAction, state: state, perform: perform)

        if state.supportsDeletion {
            Divider()
            TaskActionButton(action: .delete, state: state, role: .destructive, perform: perform)
        }
    }

    private func snoozeButtons(_ durations: [SnoozePreset]) -> some View {
        ForEach(durations) { duration in
            Button(duration.label) { perform(.snooze(duration)) }
        }
    }
}
