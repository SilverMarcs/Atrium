import SwiftUI

extension AgentProvider {
    var icon: Image {
        switch driver {
        case "codex": Image("openai.symbols")
        case "claudeAgent": Image("claude.symbols")
        case "antigravity": Image("antigravity.symbols")
        default: Image(systemName: "cpu")
        }
    }

    var color: Color {
        switch driver {
        case "codex": Color(red: 0.0, green: 0.58, blue: 0.48)
        case "claudeAgent": Color(red: 0.84, green: 0.41, blue: 0.23)
        case "antigravity": Color(red: 0.26, green: 0.52, blue: 0.96)
        default: .accentColor
        }
    }
}
