nonisolated extension SendMode: Identifiable {
    static let key = "sendMode"

    var id: Self { self }

    var title: String {
        switch self {
        case .steer: "Steer"
        case .queue: "Queue"
        }
    }
}
