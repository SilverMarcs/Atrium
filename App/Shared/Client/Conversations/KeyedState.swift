import Observation

/// Observe each conversation independently. A subscript key path remains
/// stable across removal and reinsertion, without storing empty keys.
@MainActor
final class KeyedState<Value>: Observable {
    private let observation = ObservationRegistrar()
    private var values: [String: Value] = [:]

    subscript(key: String) -> Value? {
        get {
            observation.access(self, keyPath: \Self.[key])
            return values[key]
        }
        set {
            guard newValue != nil || values[key] != nil else { return }
            observation.withMutation(of: self, keyPath: \Self.[key]) {
                values[key] = newValue
            }
        }
    }

    /// Modify the stored value directly so streaming doesn't copy a full page.
    func update(_ key: String, _ change: (inout Value) -> Void) {
        guard values[key] != nil else { return }
        observation.withMutation(of: self, keyPath: \Self.[key]) {
            guard let index = values.index(forKey: key) else { return }
            change(&values.values[index])
        }
    }
}
