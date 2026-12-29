import Darwin
import Foundation

/// The JSON Lines files agents save their sessions in. They grow to many
/// megabytes, so they're searched for markers without parsing every line, and
/// read again only for the lines appended since.
nonisolated enum JSONLines {
    /// A record's ISO 8601 timestamp, with the fractional seconds agents write.
    static func date(_ timestamp: String) -> Date? {
        try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp)
    }

    /// What was found in the whole lines of a file read so far.
    struct Scan<State> {
        var state: State
        private let initial: State
        private var scanned = 0

        init(_ initial: State) {
            state = initial
            self.initial = initial
        }

        /// Reads the whole lines appended since the last read into `state`.
        /// A line still being written waits for the next read; a file that
        /// shrank or no longer ends a line where the last read did, as one
        /// rewritten, is read again from its start.
        mutating func read(_ url: URL, size: Int, _ body: (Data, Range<Int>, inout State) throws -> Void) throws {
            if size < scanned { self = Self(initial) }
            guard scanned < size else { return }
            let data = try Data(contentsOf: url, options: .alwaysMapped)
            if scanned > 0, scanned <= data.count, data[scanned - 1] != 10 { self = Self(initial) }
            guard scanned < data.count, let end = data[scanned...].lastIndex(of: 10) else { return }
            try body(data, scanned..<end, &state)
            scanned = end + 1
        }
    }

    /// Calls `body` with each line among those in `range` that contains
    /// `marker`, in file order or newest first, until it returns false.
    /// `range` starts a line. Newest first, the range is searched a chunk at a
    /// time from its end, so finding a recent line doesn't read all of it.
    static func forEachLine(containing marker: String, in data: Data, _ range: Range<Int>, newestFirst: Bool,
                            _ body: (Range<Int>) -> Bool) {
        let marker = Array(marker.utf8)
        let anchors = anchors(of: marker)
        let chunk = newestFirst ? 1 << 20 : range.count
        var upper = range.upperBound
        var seen = range.upperBound
        while upper > range.lowerBound {
            let lower = max(range.lowerBound, upper - chunk)
            // A match can straddle the chunk's end; lines already passed to `body` are skipped.
            let window = lower..<min(range.upperBound, upper + marker.count - 1)
            var lines: [Range<Int>] = []
            data.withUnsafeBytes { buffer in
                guard let base = buffer.baseAddress else { return }
                var position = window.lowerBound
                while position < window.upperBound,
                      let offset = find(marker, anchors: anchors, in: base, position..<window.upperBound) {
                    let start = buffer[range.lowerBound..<offset].lastIndex(of: 10).map { $0 + 1 } ?? range.lowerBound
                    let end = buffer[offset..<range.upperBound].firstIndex(of: 10) ?? range.upperBound
                    position = end + 1
                    if start < seen { lines.append(start..<end) }
                }
            }
            for line in newestFirst ? lines.reversed() : lines {
                guard body(line) else { return }
            }
            seen = lines.first?.lowerBound ?? seen
            upper = lower
        }
    }

    /// Where the first or last `marker` among the bytes in `range` ends.
    static func position(of marker: String, in data: Data, _ range: Range<Int>, last: Bool = false) -> Int? {
        let marker = Array(marker.utf8)
        let anchors = anchors(of: marker)
        return data.withUnsafeBytes { buffer -> Int? in
            guard let base = buffer.baseAddress else { return nil }
            var found: Int?
            var position = range.lowerBound
            while position < range.upperBound,
                  let match = find(marker, anchors: anchors, in: base, position..<range.upperBound) {
                let end = match + marker.count
                found = end
                guard last else { break }
                position = end
            }
            return found
        }
    }

    /// The JSON string that the first or last `marker`, ending in the
    /// string's opening quote, introduces among the bytes in `range`. Only the
    /// string itself is decoded. Nil for an empty one.
    static func string(after marker: String, in data: Data, _ range: Range<Int>, last: Bool = false) -> String? {
        guard let start = position(of: marker, in: data, range, last: last) else { return nil }
        var escaped = false
        for index in start..<range.upperBound {
            let byte = data[index]
            if escaped { escaped = false }
            else if byte == UInt8(ascii: "\\") { escaped = true }
            else if byte == UInt8(ascii: "\"") {
                return (try? JSONDecoder().decode(String.self, from: data[(start - 1)...index])).flatMap { $0.isEmpty ? nil : $0 }
            }
        }
        return nil
    }

    /// Where `marker` first starts among the bytes in `range`, as `memmem`
    /// finds it. `memmem` compares byte by byte, about 1 GB/s; this compares
    /// 32 places at a time on two of the marker's rarer bytes, and the whole
    /// marker only where both match, which makes scanning gigabytes of
    /// transcripts on a first launch several times faster.
    private static func find(_ marker: [UInt8], anchors: (Int, Int), in base: UnsafeRawPointer, _ range: Range<Int>) -> Int? {
        let count = marker.count
        guard count > 0 else { return range.lowerBound }
        guard range.count >= count else { return nil }
        let first = SIMD32<UInt8>(repeating: marker[anchors.0]), second = SIMD32<UInt8>(repeating: marker[anchors.1])
        var start = range.lowerBound
        let lastStart = range.upperBound - count
        return marker.withUnsafeBytes { marker -> Int? in
            guard let bytes = marker.baseAddress else { return nil }
            // Each load ends before `lastStart + 31 + anchor`, inside the range.
            while start + 31 <= lastStart {
                let candidates = ((base + start + anchors.0).loadUnaligned(as: SIMD32<UInt8>.self) .== first)
                    .& ((base + start + anchors.1).loadUnaligned(as: SIMD32<UInt8>.self) .== second)
                if any(candidates) {
                    for offset in 0..<32 where candidates[offset] && memcmp(base + start + offset, bytes, count) == 0 {
                        return start + offset
                    }
                }
                start += 32
            }
            while start <= lastStart {
                if memcmp(base + start, bytes, count) == 0 { return start }
                start += 1
            }
            return nil
        }
    }

    /// Two of the marker's bytes least common in transcripts, which are JSON
    /// around prose, code and base64: brackets and underscores are rarest,
    /// then other punctuation, then letters and digits, then quotes.
    private static func anchors(of marker: [UInt8]) -> (Int, Int) {
        func rank(_ byte: UInt8) -> Int {
            switch byte {
            case UInt8(ascii: "["), UInt8(ascii: "]"): 0
            case UInt8(ascii: "{"), UInt8(ascii: "}"): 1
            case UInt8(ascii: "_"): 2
            case UInt8(ascii: ":"), UInt8(ascii: "-"), UInt8(ascii: ","): 3
            case UInt8(ascii: "A")...UInt8(ascii: "Z"): 4
            case UInt8(ascii: "\""): 6
            default: 5
            }
        }
        let order = marker.indices.sorted { (rank(marker[$0]), $0) < (rank(marker[$1]), $1) }
        guard let first = order.first else { return (0, 0) }
        let second = order.dropFirst().first { marker[$0] != marker[first] } ?? order.dropFirst().first ?? first
        return (first, second)
    }
}

/// A scan can be saved across launches, so a file is read again only from where it was left.
nonisolated extension JSONLines.Scan: Codable where State: Codable {}
