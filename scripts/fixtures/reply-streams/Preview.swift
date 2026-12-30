import AppKit
import SwiftMarkdownView
import SwiftUI

/// A native comparison using the same package build as Diffs. Both columns
/// receive the same snapshots on the same run loop. Skip the initial silence.
@Observable
private final class Stream {
    var text = ""
    var live = true
}

private struct Panel: View {
    let stream: Stream
    let fading: Bool
    let provider: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(fading ? "Soft fade" : "Current").font(.system(size: 18, weight: .semibold))
                Spacer()
                Text(provider).font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
            }.padding(.horizontal, 20)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if !stream.text.isEmpty {
                            if fading {
                                markdown(stream.live ? LiveReplyMarkdown.display(stream.text) : stream.text)
                                    .fadeReplyAppends(isLive: stream.live)
                                    .transition(.opacity.animation(.easeOut(duration: 0.2)))
                            } else {
                                markdown(stream.text)
                                    .transition(.opacity.animation(.easeOut(duration: 0.25).delay(0.12)))
                            }
                        }
                        Color.clear.frame(height: 14).id("end")
                    }.padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
                .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentSize.height }) { old, new in
                    guard new > old else { return }
                    withAnimation(.easeOut(duration: 0.25)) {
                        proxy.scrollTo("end", anchor: .bottom)
                    }
                }
            }
        }.padding(.top, 16).frame(width: 460, height: 480)
    }

    private func markdown(_ text: String) -> some View {
        SwiftMarkdownView(text)
            .markdownFontSize(15)
            .markdownCodeTheme(light: "atom-one-light", dark: "atom-one-dark")
            .transaction { $0.animation = nil }
    }
}

@main
enum Preview {
    static func main() throws {
        let trace = try ReplyCapture.load(CommandLine.arguments[1])
        let stream = Stream()
        NSApplication.shared.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 922, height: 480),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let view = NSHostingView(rootView: HStack(spacing: 0) {
            Panel(stream: stream, fading: false, provider: trace.provider.capitalized)
            Divider().frame(width: 2)
            Panel(stream: stream, fading: true, provider: trace.provider.capitalized)
        }.background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = view
        window.center()
        window.orderFrontRegardless()

        let snapshots = trace.snapshots()
        let first = snapshots[0].ms
        let start = CACurrentMediaTime() + 0.4
        var pending = snapshots[...]
        let end = max(trace.completedMS, snapshots.last!.ms) + 500
        var changes = [[Int](), [Int]()]
        var columns = [NSTextView?](repeating: nil, count: 2)
        var last = [0, 0]
        var fades = 0
        var fading = false
        while true {
            let now = first + Int((CACurrentMediaTime() - start) * 1000)
            stream.live = now < trace.completedMS
            while let snapshot = pending.first, now >= snapshot.ms {
                stream.text = pending.removeFirst().text
            }
            // Sample the native text storage, including placeholder changes.
            // These are observed times and can drift under load.
            func sample(_ node: NSView) {
                if let text = node as? NSTextView, text.layoutManager is MarkdownLayoutManager {
                    let column = text.convert(.zero as CGPoint, to: view).x < view.bounds.midX ? 0 : 1
                    if column == 1 {
                        let active = text.layer?.mask != nil
                        if active && !fading { fades += 1 }
                        fading = active
                    }
                    columns[column] = text
                    if let length = text.textStorage?.length, length != last[column] {
                        changes[column].append(now)
                        last[column] = length
                    }
                }
                for child in node.subviews { sample(child) }
            }
            sample(view)
            if now > end { break }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.004))
        }
        for (label, times) in zip(["current", "fading"], changes) {
            let gaps = zip(times, times.dropFirst()).map { $1 - $0 }.sorted()
            precondition(!gaps.isEmpty, "No Markdown changes observed")
            print("\(trace.provider) \(label) — \(times.count) native changes, median gap \(gaps[gaps.count / 2]) ms")
        }
        print("\(fades) fades")
        precondition(fades > 0 && !fading)
        precondition(!stream.live && pending.isEmpty)
        precondition(last[0] > 0 && columns[0]?.string == columns[1]?.string, "Final rendered text differs")
    }
}
