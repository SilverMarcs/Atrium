extension SnoozeDuration {
    var title: String {
        switch self {
        case .threeHours: "3 Hours"
        case .sixHours: "6 Hours"
        case .oneDay: "1 Day"
        case .twoDays: "2 Days"
        case .indefinite: "Indefinite"
        }
    }
}
