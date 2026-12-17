import Foundation

/// Preserve readable paired devices when one saved entry is invalid.
nonisolated struct LossyRows<Element: Decodable>: Decodable {
    let values: [Element]

    init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var values: [Element] = []
        while !container.isAtEnd {
            let entry = try container.superDecoder()
            if let value = try? Element(from: entry) { values.append(value) }
        }
        self.values = values
    }
}
