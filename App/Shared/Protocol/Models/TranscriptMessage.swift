import Foundation

nonisolated extension T3TranscriptPage {
    init() { self.init(messages: [], queue: [], acknowledged: [], hasEarlier: false) }
}

nonisolated extension TranscriptMessage {
    var text: String { blocks.compactMap(\.text).joined(separator: "\n") }
}
