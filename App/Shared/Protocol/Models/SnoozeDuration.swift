import Foundation

/// How long a task stays snoozed before it comes back.
nonisolated enum SnoozeDuration: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
    case threeHours = "3h"
    case sixHours = "6h"
    case oneDay = "1d"
    case twoDays = "2d"
    case indefinite

    /// What swiping snoozes for until the host's setting is changed.
    static let `default`: SnoozeDuration = .oneDay

    var id: Self { self }

    /// When a snooze starting at `start` ends, in local time: a day keeps the
    /// time of day across daylight saving changes. An indefinite snooze uses
    /// distantFuture so it persists like a timed snooze without scheduling a wake.
    func end(from start: Date = .now, in calendar: Calendar = .current) -> Date {
        switch self {
        case .threeHours: calendar.date(byAdding: .hour, value: 3, to: start) ?? start
        case .sixHours: calendar.date(byAdding: .hour, value: 6, to: start) ?? start
        case .oneDay: calendar.date(byAdding: .day, value: 1, to: start) ?? start
        case .twoDays: calendar.date(byAdding: .day, value: 2, to: start) ?? start
        case .indefinite: .distantFuture
        }
    }
}
