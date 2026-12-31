import SwiftUI

extension EnvironmentValues {
    @Entry var isTaskListVisible = false
    /// Pushes a destination over the task on screen.
    @Entry var openRoute: (Route) -> Void = { _ in }
    /// Opens a new side chat in place of the one on screen.
    @Entry var replaceSideChat: (TaskRef) -> Void = { _ in }
}
