import SwiftUI

extension View {
    /// The glass of the composer's field: a capsule at rest, and the rounded
    /// panel it grows into.
    func composerFieldGlass(isExpanded: Bool = false) -> some View {
        glassEffect(.regular, in: .rect(cornerRadius: isExpanded ? ComposerMetrics.cornerRadius : ComposerMetrics.restingRowHeight / 2))
    }

    /// The glass circle of a button beside the field, which melts away once
    /// the field has grown around the button.
    func composerButtonGlass(isVisible: Bool = true) -> some View {
        glassEffect(isVisible ? .regular.interactive() : .identity, in: .circle)
    }
}

#if os(iOS)
/// A plain text field and one round button, in the composer's shape, size
/// and spacing, for inputs that don't need the whole `ComposerBar`. As the
/// composer does, it sits as far from the bottom as from the sides, further
/// at rest than above the keyboard. There it can also grow into the
/// composer's panel, with the button in a row under the text.
struct ComposerInlineBar<Field: View, Action: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isFocused: FocusState<Bool>.Binding
    /// Whether the keyboard is up, for its field or another.
    let isAboveKeyboard: Bool
    /// Whether it becomes the panel there, rather than staying a field
    /// beside a button.
    var growsIntoPanel = false
    @ViewBuilder let field: Field
    @ViewBuilder let action: Action
    @State private var bottomSafeArea = ComposerMetrics.homeIndicatorHeight

    private var isExpanded: Bool { growsIntoPanel && isAboveKeyboard }
    /// At rest, as far from the bottom as from the sides wherever it's shown:
    /// an iPad's sheet and an iPhone with a Home button have no home
    /// indicator to sit in. A keyboard on its way out still counts as
    /// safe area, so it's no more than the home indicator's.
    private var bottomPadding: CGFloat {
        isAboveKeyboard ? ComposerMetrics.expandedMargin
            : ComposerMetrics.restingMargin - min(bottomSafeArea, ComposerMetrics.homeIndicatorHeight)
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            field
                .textFieldStyle(.plain)
                .focused(isFocused)
                .padding(.horizontal, ComposerMetrics.textInset)
                .padding(.top, 12)
                .padding(.bottom, isExpanded ? 4 : 12)
                .frame(maxWidth: .infinity, minHeight: isExpanded ? nil : ComposerMetrics.restingRowHeight)
                .padding(.bottom, isExpanded ? ComposerMetrics.rowHeight : 0)
                // Keeps taps around the text from reaching what's behind.
                .contentShape(.rect)
                .onTapGesture { isFocused.wrappedValue = true }
                .composerFieldGlass(isExpanded: isExpanded)
                .padding(.trailing, isExpanded ? 0 : ComposerMetrics.restingButtonSize + ComposerMetrics.restingSpacing)
            action
        }
        .padding(.horizontal, ComposerMetrics.margin(isExpanded: isAboveKeyboard))
        .padding(.top, 10)
        .padding(.bottom, bottomPadding)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomSafeArea = $0 }
        .animation(ComposerMetrics.expansionAnimation(reduceMotion: reduceMotion), value: isAboveKeyboard)
    }
}

/// The composer's Send for a `ComposerInlineBar`: on its own glass at rest,
/// and the smaller filled circle inside the panel.
struct ComposerInlineSendButton: View {
    let isExpanded: Bool
    let isEnabled: Bool
    let isSending: Bool
    let send: () -> Void

    var body: some View {
        let state: ComposerSendState = isSending ? .sending : .send
        ComposerBarActionButton(
            state: state, isExpanded: isExpanded, isEditing: false, followUp: nil,
            isEnabled: isEnabled, perform: send
        )
        .background {
            ComposerBarActionGlass(state: state, isExpanded: isExpanded, isCollapsed: false, isEnabled: isEnabled || isSending)
        }
    }
}
#endif
