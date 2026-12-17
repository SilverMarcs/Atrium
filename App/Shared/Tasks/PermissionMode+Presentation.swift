extension PermissionMode {
    var title: String {
        switch self {
        case .approvalRequired: "Supervised"
        case .autoAcceptEdits: "Auto-Accept Edits"
        case .auto: "Auto"
        case .fullAccess: "Full Access"
        }
    }

    var symbolName: String {
        switch self {
        case .approvalRequired: "hand.raised"
        case .autoAcceptEdits: "pencil.line"
        case .auto: "checkmark.shield"
        case .fullAccess: "exclamationmark.shield"
        }
    }
}
