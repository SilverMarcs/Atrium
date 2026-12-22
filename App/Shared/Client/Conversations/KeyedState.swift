import Observation

/// A dictionary that views observe one key at a time. Reading `state[key]`
/// in a view's body makes it depend on that key alone, so a change to another
/// task's transcript doesn't update the chat on screen.
///
/// Iterating keys or values isn't observed; it's for model code.
@MainActor
final class KeyedState<Value> {
    @Observable
    final class Slot {
        var value: Value?
        var hasContent = false
    }

    private var slots: [String: Slot] = [:]
    private let nonempty: (Value) -> Bool

    init(nonempty: @escaping (Value) -> Bool = { _ in true }) {
        self.nonempty = nonempty
    }

    private func slot(_ key: String) -> Slot {
        if let slot = slots[key] { return slot }
        // Created on first read too, so the reader hears when the key gets a value.
        let slot = Slot()
        slots[key] = slot
        return slot
    }

    subscript(key: String) -> Value? {
        get { slot(key).value }
        set {
            guard newValue != nil || slots[key]?.value != nil else { return }
            let slot = slot(key)
            slot.value = newValue
            slot.hasContent = newValue.map(nonempty) ?? false
        }
    }

    subscript(key: String, default defaultValue: @autoclosure () -> Value) -> Value {
        get { self[key] ?? defaultValue() }
        set { self[key] = newValue }
    }

    /// Observe just presence (or nonempty content for a collection), so
    /// updating a row or streaming more text doesn't refresh its container.
    func hasContent(for key: String) -> Bool { slot(key).hasContent }

    /// Keys that hold a value.
    var keys: [String] { slots.compactMap { $0.value.value == nil ? nil : $0.key } }

    @discardableResult
    func removeValue(forKey key: String) -> Value? {
        guard let value = slots[key]?.value else { return nil }
        self[key] = nil
        return value
    }

    func removeAll() {
        for key in keys { self[key] = nil }
    }
}

extension KeyedState where Value: Equatable {
    /// Reconcile a complete snapshot without invalidating unchanged keys.
    func replace(with values: [String: Value]) {
        for key in keys where values[key] == nil { self[key] = nil }
        for (key, value) in values where self[key] != value { self[key] = value }
    }
}
