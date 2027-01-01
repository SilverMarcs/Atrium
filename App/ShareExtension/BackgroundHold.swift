/// The share extension's stand-in for the app's `BackgroundHold`, which the
/// shared client code takes. The share sheet stays open until the host has
/// what was sent, so the extension has nothing to keep running afterwards,
/// and it can't ask for background time the way an app does.
@MainActor
final class BackgroundHold {
    init(_ name: String) {}

    func end() {}
}
