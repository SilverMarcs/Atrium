import SwiftUI

/// One screen's current chat. Old layout callbacks keep writing to the old
/// log, even when the same detail view has already switched to another task.
@MainActor
final class TimelineLogs {
    private var current: (ref: TaskRef, log: TimelineLog)?

    func report(for ref: TaskRef) -> String? {
        guard let current, current.ref == ref else { return nil }
        return current.log.report()
    }

    func log(for ref: TaskRef) -> TimelineLog {
        if let current, current.ref == ref { return current.log }
        let log = TimelineLog()
        current = (ref, log)
        return log
    }
}

/// Deliberately unobserved. Keep the opening layout and a ring of recent
/// events. Scroll samples are formatted only when the reader copies the log.
@MainActor
final class TimelineLog {
    private enum Event {
        case note(String)
        case scroll(ScrollGeometry, pinned: Bool, reading: Bool)
    }

    private struct Entry {
        let time: TimeInterval
        let event: Event
    }

    private static let opening = 64
    private static let capacity = 2048
    private let start = ProcessInfo.processInfo.systemUptime
    private var entries: [Entry] = []
    private var count = 0
    // Pending and confirmed rows can briefly share a message ID. Removing
    // the outgoing view must leave the replacement visible in the report.
    private var visible: [Namespace.ID: String] = [:]
    private weak var flights: PromptFlights?

    func opened(_ flights: PromptFlights, provider: AgentProvider) {
        self.flights = flights
        flights.timelineLog = self
        note("open provider=\(provider.rawValue)")
    }

    func note(_ text: String) {
        append(.note(text))
    }

    func flight(_ event: String, _ flight: PromptFlight) {
        let layer = flight.layer
        let row = flight.rowFrame.map { "\($0.minY.pt)...\($0.maxY.pt)" } ?? "-"
        let drawn = layer.presentation().map { copy in
            (copy.position.y + (copy.sublayers?.first?.frame.minY ?? 0)).pt
        } ?? "-"
        note("flight \(TimelineLog.tag(flight.rowID)) \(event) target=\(layer.position.y.pt) drawn=\(drawn) row=\(row) waiting=\(flight.awaitsRoom)")
    }

    func phase(_ phase: ScrollPhase, geometry: ScrollGeometry, pin: TimelinePin) {
        note("phase=\(phase) pinned=\(pin.isPinned) reading=\(pin.isReaderScrolling) y=\(geometry.contentOffset.y.pt)")
    }

    func scroll(_ geometry: ScrollGeometry, pin: TimelinePin) {
        append(.scroll(geometry, pinned: pin.isPinned, reading: pin.isReaderScrolling))
    }

    private func append(_ event: Event) {
        let entry = Entry(time: ProcessInfo.processInfo.systemUptime - start, event: event)
        if entries.count < Self.capacity {
            entries.append(entry)
        } else {
            entries[next] = entry
        }
        count += 1
    }

    private var next: Int {
        Self.opening + (count - Self.opening) % (Self.capacity - Self.opening)
    }

    // Process-local tags let a scroll target be matched to a visible row
    // without copying message identifiers, paths, or transcript text.
    static func tag(_ id: String?) -> String {
        guard let id else { return "-" }
        return String(UInt32(truncatingIfNeeded: id.hashValue), radix: 16)
    }

    func visibility(_ id: String, instance: Namespace.ID, shown: Bool) {
        let tag: String
        if shown {
            tag = Self.tag(id)
            guard visible.updateValue(tag, forKey: instance) != tag else { return }
        } else {
            guard let removed = visible.removeValue(forKey: instance) else { return }
            tag = removed
        }
        note("row \(shown ? "+" : "-")\(tag) visible=\(visible.count)")
    }

    func report() -> String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        #if os(iOS)
        let platform = UIDevice.current.model
        #else
        let platform = "Mac"
        #endif
        var lines = ["Diffs \(version) (\(build)) · \(platform) · \(ProcessInfo.processInfo.operatingSystemVersionString)",
                     "Timeline · milliseconds since open · points · \(count) events"]
        func write(_ slice: ArraySlice<Entry>) {
            var previous: Event?
            for entry in slice {
                var text: String
                switch entry.event {
                case .note(let note):
                    text = note
                case .scroll(let g, let pinned, let reading):
                    text = "scroll y=\(g.contentOffset.y.pt) toEnd=\(g.distanceToEnd.pt)"
                    // Keep every offset, but avoid repeating the same dimensions throughout a swipe.
                    if case .scroll(let old, pinned, reading) = previous,
                       old.contentSize == g.contentSize, old.containerSize == g.containerSize,
                       old.contentInsets == g.contentInsets { break }
                    text += " content=\(g.contentSize.height.pt) view=\(g.containerSize.width.pt)x\(g.containerSize.height.pt)"
                        + " insets=\(g.contentInsets.top.pt)/\(g.contentInsets.bottom.pt) pinned=\(pinned) reading=\(reading)"
                }
                previous = entry.event
                lines.append("\(Int(entry.time * 1000)) \(text)")
            }
        }
        if count > entries.count {
            write(entries.prefix(Self.opening))
            lines.append("… \(count - entries.count) events omitted …")
            write(entries[next...])
            write(entries[Self.opening..<next])
        } else {
            write(entries[...])
        }
        let tags = visible.values.sorted().joined(separator: ",")
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
        lines.append("\(elapsed) copy visible=\(visible.count) [\(tags)]")
        if let view = flights?.scrollView {
            #if os(iOS)
            lines.append("UIKit y=\(view.contentOffset.y.pt) bounds=\(view.bounds.height.pt) content=\(view.contentSize.height.pt)"
                + " adjustedInsets=\(view.adjustedContentInset.top.pt)/\(view.adjustedContentInset.bottom.pt)"
                + " dragging=\(view.isDragging) decelerating=\(view.isDecelerating)")
            #else
            lines.append("AppKit y=\(view.contentView.bounds.minY.pt) bounds=\(view.contentView.bounds.height.pt) document=\((view.documentView?.frame.height ?? 0).pt)")
            #endif
            lines.append("window=\(view.window != nil) hidden=\(view.isHidden) sending=\(flights?.isSending == true)")
        } else {
            lines.append("native scroll view unavailable")
        }
        return lines.joined(separator: "\n")
    }
}

private extension CGFloat {
    var pt: String { String(format: "%.1f", Double(self)) }
}

extension View {
    /// A tall reply may fill the entire viewport with only a fraction of
    /// its own height visible. A lazy row can also disappear on a rebuild.
    func timelineRow(_ id: String, log: TimelineLog) -> some View {
        modifier(TimelineRowDiagnostics(id: id, log: log))
    }
}

private struct TimelineRowDiagnostics: ViewModifier {
    let id: String
    let log: TimelineLog
    @Namespace private var instance

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { height in
                log.note("measure \(TimelineLog.tag(id)) height=\(height.pt)")
            }
            .onScrollVisibilityChange(threshold: 0.001) { log.visibility(id, instance: instance, shown: $0) }
            .onDisappear { log.visibility(id, instance: instance, shown: false) }
    }
}

/// Observe the same layout inputs on both platforms without feeding any
/// measurements back into the scroll view.
struct TimelineDiagnostics: ViewModifier {
    let log: TimelineLog
    let item: HostTask
    let flights: PromptFlights
    let pin: TimelinePin
    let anchor: TimelineAnchorSpace
    let rows: Int
    let lastRow: String?
    let stack: Int

    private struct Layout: Equatable {
        let log: ObjectIdentifier
        let loaded: Int?
        let rows: Int
        let lastRow: String?
        let stack: Int
        let visit: UUID?
        let refreshing: Bool
        let earlier: Bool
        let loadingEarlier: Bool
        let failed: Bool
        let status: AgentThreadStatus
        let anchor: String?
        let offset: CGFloat
        let turnHeight: CGFloat
        let minimum: CGFloat
    }

    func body(content: Content) -> some View {
        let host = item.host
        let id = item.task.id
        let layout = Layout(
            log: ObjectIdentifier(log), loaded: host.conversations.transcripts[id]?.count,
            rows: rows, lastRow: lastRow, stack: stack, visit: host.transcriptVisit(in: id),
            refreshing: host.isRefreshingTranscript(in: id), earlier: host.hasEarlierMessages(in: id),
            loadingEarlier: host.isLoadingEarlierMessages(in: id), failed: host.transcriptErrors[id] != nil,
            status: item.task.status, anchor: anchor.anchorID, offset: anchor.promptOffset,
            turnHeight: anchor.turnHeight, minimum: anchor.turnMinimumHeight
        )
        content
            .onScrollGeometryChange(for: ScrollGeometry.self, of: { $0 }) { _, geometry in
                log.scroll(geometry, pin: pin)
            }
            .onChange(of: layout.log, initial: true) { log.opened(flights, provider: item.task.provider) }
            .onChange(of: layout, initial: true) {
                let loaded = layout.loaded.map(String.init) ?? "nil"
                log.note("layout stack=\(stack) loaded=\(loaded) rows=\(rows) last=\(TimelineLog.tag(lastRow))"
                    + " visit=\(TimelineLog.tag(layout.visit?.uuidString)) refresh=\(layout.refreshing) earlier=\(layout.earlier)/\(layout.loadingEarlier)"
                    + " error=\(layout.failed) status=\(layout.status.rawValue) anchor=\(TimelineLog.tag(layout.anchor))"
                    + " offset=\(layout.offset.pt) turn=\(layout.turnHeight.pt) min=\(layout.minimum.pt)")
            }
            .onDisappear { log.note("disappear") }
    }
}
