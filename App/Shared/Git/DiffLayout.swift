import Foundation

/// How a diff is laid out: removed and added lines in one column, or the old
/// file beside the new one.
enum DiffLayout: String, CaseIterable, Identifiable {
    case unified
    case sideBySide

    /// The app's one diff layout, set in Settings and by each diff's toggle.
    static let key = "diffLayout"

    /// The layout until Settings picks one: side by side on the Mac, where
    /// diffs show wide enough for it, unified on iPhone and iPad.
    #if os(macOS)
    static let standard = DiffLayout.sideBySide
    #else
    static let standard = DiffLayout.unified
    #endif

    var id: Self { self }

    var title: String {
        switch self {
        case .unified: "Unified"
        case .sideBySide: "Side by Side"
        }
    }
}
