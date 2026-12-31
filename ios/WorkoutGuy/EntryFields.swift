import SwiftUI
import WorkoutDomain
import WorkoutStore

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var validName: Bool { !trimmed.isEmpty && trimmed.utf16.count <= Limits.name }
    var amount: Double? { WeightEntry.parse(trimmed) }
    var weight: Double? { amount }
    func repCount() -> Int? {
        guard let n = Int(trimmed), (1...Limits.value).contains(n) else { return nil }
        return n
    }
}

extension RecordValue {
    // Display summaries round and group numbers. Keep editable values lossless.
    var entryText: String {
        if let int { return String(int) }
        guard let number else { return "" }
        return WeightEntry.format(number)
    }
}

extension View {
    /// Shows Done above the on-screen keyboard while a field in this list or form is being edited.
    /// Goes outside its other bottom bars.
    ///
    /// A page that pins a button above Done passes where the button's row starts on screen. While Done
    /// shows, `editing` is the height from the edited field down to that row. On iOS 18 it stays nil.
    func keyboardDone(_ identifier: String = "keyboard.done", room: CGFloat = KeyboardDone.room,
                      above row: CGFloat? = nil, editing: Binding<CGFloat?> = .constant(nil)) -> some View {
        modifier(KeyboardDone(identifier: identifier, room: room, row: row, editing: editing))
    }
}

/// From iOS 26 on, the system's bar above the keyboard is clear. It covers the field being edited
/// and takes the taps around it. There, Done gets a bar that is part of the page, so the page ends
/// above it. A hardware keyboard needs no bar.
struct KeyboardDone: ViewModifier {
    /// Between the field's text and the bar. iOS brings only the text into view, not its taller box
    /// and the buttons beside it.
    static let room: CGFloat = 24

    let identifier: String
    /// 0 if the page has another bar in between.
    let room: CGFloat
    let row: CGFloat?
    @Binding var editing: CGFloat?
    @State private var open = false
    /// The height from the edited field down to `row`. Nil if the field isn't on this page, but in a
    /// sheet above it.
    @State private var below: CGFloat?
    @State private var marker = PageMarker()
    @State private var height: CGFloat = 0
    /// The pinned Log set button is in between. It leaves room for the field itself.
    @State private var pinned = false
    @Environment(\.workoutTheme) private var theme

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            let shown = open && below != nil, added = shown ? height : 0
            content
                .background { marker }
                .onReceive(posts(UITextField.textDidBeginEditingNotification)) { begin($0.object) }
                .onReceive(posts(UITextView.textDidBeginEditingNotification)) { begin($0.object) }
                .onReceive(posts(UIResponder.keyboardWillChangeFrameNotification)) { post in
                    let keyboard = post.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                    withAnimation(.keyboard) {
                        open = marker.window.map { $0.bounds.maxY - (keyboard?.minY ?? .infinity) > 100 } ?? false
                    }
                }
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentInsets.bottom } action: { _, _ in marker.reveal() }
                .onPreferenceChange(BottomBarHeight.self) { [$pinned] bar in $pinned.wrappedValue = bar > 0 }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if shown {
                        HStack {
                            Spacer()
                            button.buttonStyle(WorkoutButtonStyle(variant: .ghost, size: .small, expand: false))
                        }
                        .padding(.horizontal, 8)
                        // As in the system's bar, so the page keeps its room.
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .background(theme.base)
                        .overlay(alignment: .top) { theme.line.frame(height: 1) }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                        .padding(.top, pinned ? 0 : room)
                        .transition(.withKeyboard)
                    }
                }
                // The Undo notice stays above it.
                .transformPreference(BottomBarHeight.self) { $0 += added }
                .onChange(of: shown ? below : nil) { withAnimation(.keyboard) { editing = shown ? below : nil } }
        } else {
            // The keyboard's bar is the system's grey, not the theme's page.
            content.toolbar { ToolbarItem(placement: .keyboard) { button.workoutSystemSurface() } }
        }
    }

    private var button: some View {
        Button("Done") {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        .accessibilityIdentifier(identifier)
    }

    private func begin(_ field: Any?) {
        below = marker.begin(field).map { bottom in max(Self.room, (row ?? 0) - bottom) }
    }

    private func posts(_ name: Notification.Name) -> NotificationCenter.Publisher {
        NotificationCenter.default.publisher(for: name)
    }
}

extension Animation {
    /// How the on-screen keyboard moves.
    static var keyboard: Animation { .interpolatingSpring(mass: 3, stiffness: 1000, damping: 500) }
}

extension AnyTransition {
    /// For a bar above the keyboard. It comes up from behind it, instead of waiting for it halfway up.
    static var withKeyboard: AnyTransition { .offset(y: 400) }
}

/// An empty view that knows which page it is on: a screen of a navigation stack, a sheet or the app's root.
private struct PageMarker: UIViewRepresentable {
    private final class Place {
        weak var view: UIView?
        weak var field: UITextField?
    }
    private let place = Place()

    var window: UIWindow? { place.view?.window }

    /// Where the field that is now being edited ends on screen. Nil if it is on another page.
    func begin(_ field: Any?) -> CGFloat? {
        var above: UIResponder? = place.view
        while let next = above, !(next is UIViewController) { above = next.next }
        guard let page = (above as? UIViewController)?.view, let field = field as? UIView,
              field.isDescendant(of: page) else { return nil }
        place.field = field as? UITextField
        return field.convert(field.bounds, to: nil).maxY
    }

    /// Scrolls the edited field out from under the bars. iOS does the same, but only once the keyboard
    /// is up, and until then the field would be covered.
    func reveal() {
        var above = place.field?.superview
        while let next = above, !(next is UIScrollView) { above = next.superview }
        guard let field = place.field, field.isFirstResponder, let list = above as? UIScrollView else { return }
        let end = list.bounds.maxY - list.adjustedContentInset.bottom
        let covered = field.convert(field.bounds, to: list).maxY - end
        guard covered > 0 else { return }
        list.setContentOffset(CGPoint(x: list.contentOffset.x, y: list.contentOffset.y + covered), animated: true)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        place.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { place.view = view }
}
