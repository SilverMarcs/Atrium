import Foundation

@main
enum Tests {
    static func main() throws {
        precondition(LiveReplyMarkdown.display("Tracking **what") == "Tracking **what**")
        precondition(LiveReplyMarkdown.display("- **Capture an ") == "- **Capture an** ")
        precondition(LiveReplyMarkdown.display("Earlier **complete** then **new") == "Earlier **complete** then **new**")
        precondition(LiveReplyMarkdown.display("👋🏽 **বাংলা") == "👋🏽 **বাংলা**")
        for line in ["**done**", "**", "2**3", "`**value`", "\\**literal", "```swift\n**value", "~~~\n**value"] {
            precondition(LiveReplyMarkdown.display(line) == line)
        }
        for name in ["codex", "claude"] {
            let capture = try ReplyCapture.load(name)
            let raw = capture.deltas
            let snapshots = capture.snapshots()
            precondition(snapshots.last?.text == raw.map(\.text).joined())
            precondition(snapshots.first?.ms == raw.first?.ms)
            precondition(zip(snapshots, snapshots.dropFirst()).allSatisfy { $1.ms > $0.ms && $1.text.hasPrefix($0.text) })
            let sizes = zip([""] + snapshots.map(\.text), snapshots).map { $1.text.count - $0.count }
            print("\(name) \(capture.model) — \(raw.count) deltas, first \(raw.first!.ms) ms, last \(raw.last!.ms) ms, done \(capture.completedMS) ms")
            print("  \(snapshots.count) updates, largest append \(sizes.max()!) characters, full text \(snapshots.last!.ms) ms")
        }
    }
}
