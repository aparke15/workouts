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
    /// A page that pins a button above Done marks the row that the button comes from. While Done shows,
    /// `editing` is the height from the edited field down to that row. On iOS 18 it stays nil.
    func keyboardDone(_ identifier: String = "keyboard.done", room: CGFloat = KeyboardDone.room,
                      above row: ViewMarker? = nil, editing: Binding<CGFloat?> = .constant(nil)) -> some View {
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
    let row: ViewMarker?
    @Binding var editing: CGFloat?
    @State private var open = false
    /// The height from the edited field down to `row`. Nil if the field isn't on this page, but in a
    /// sheet above it.
    @State private var below: CGFloat?
    @State private var edited = Edited()
    @State private var page = ViewMarker()
    @State private var height: CGFloat = 0
    /// The pinned Log set button is in between. It leaves room for the field itself.
    @State private var pinned = false
    @Environment(\.workoutTheme) private var theme

    private final class Edited {
        weak var field: UITextField?
        /// A field with several lines.
        weak var text: UITextView?
        var watches: [NSKeyValueObservation] = []
    }

    func body(content: Content) -> some View {
        let content = content
            .background { page }
            .onReceive(posts(UITextField.textDidBeginEditingNotification)) { begin($0.object) }
            .onReceive(posts(UITextView.textDidBeginEditingNotification)) { begin($0.object) }
            .onReceive(posts(UITextView.textDidChangeNotification)) { post in
                if let text = edited.text, post.object as? UITextView === text { Self.revealLineSoon(of: text) }
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentInsets.bottom } action: { _, _ in reveal() }
        if #available(iOS 26, *) {
            let shown = open && below != nil, added = shown ? height : 0
            content
                .onReceive(posts(UIResponder.keyboardWillChangeFrameNotification)) { post in
                    let keyboard = post.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                    let bottom = page.view?.window?.bounds.maxY ?? 0
                    withAnimation(.keyboard) { open = bottom - (keyboard?.minY ?? .infinity) > 100 }
                }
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

    private func begin(_ object: Any?) {
        below = nil
        edited.field = nil
        edited.text = nil
        edited.watches = []
        // The page's controller is a screen of a navigation stack, a sheet or the app's root.
        var above: UIResponder? = page.view
        while let next = above, !(next is UIViewController) { above = next.next }
        guard let root = (above as? UIViewController)?.view, let field = object as? UIView,
              field.isDescendant(of: root) else { return }
        if let text = field as? UITextView { follow(text) }
        // iOS 18 keeps a one-line field above its own bar.
        guard #available(iOS 26, *) else { return }
        edited.field = field as? UITextField
        below = Self.room
        if let row = row?.view {
            let height = row.convert(row.bounds, to: field).minY - field.bounds.maxY
            if height > 0 { below = height }
        }
    }

    /// iOS doesn't scroll when a field with several lines grows, or its cursor moves to another line.
    private func follow(_ text: UITextView) {
        edited.text = text
        edited.watches = [
            text.layer.observe(\.bounds) { [weak text] _, _ in
                MainActor.assumeIsolated { Self.revealLineSoon(of: text) }
            },
            text.observe(\.selectedTextRange) { [weak text] _, _ in
                MainActor.assumeIsolated { Self.revealLineSoon(of: text) }
            },
        ]
    }

    /// Once the text has its new place.
    private static func revealLineSoon(of text: UITextView?) {
        Task { [weak text] in
            if let text { revealLine(of: text) }
        }
    }

    /// Scrolls the line with the cursor to where it can be seen. The whole field may not fit.
    private static func revealLine(of text: UITextView) {
        var above = text.superview
        while let next = above, !(next is UIScrollView) { above = next.superview }
        guard text.isFirstResponder, let list = above as? UIScrollView, !list.isTracking,
              let cursor = text.selectedTextRange, cursor.isEmpty else { return }
        // Past its last line the field scrolls too, or is about to grow. Both end up here again.
        let line = text.caretRect(for: cursor.end).intersection(text.bounds)
        guard !line.isNull, !line.isInfinite else { return }
        let place = text.convert(line, to: list), inset = list.adjustedContentInset
        var end = list.bounds.maxY - inset.bottom
        // From iOS 26 on, the bar keeps this room itself.
        if #unavailable(iOS 26) { end -= room }
        let covered = place.maxY - end, over = list.bounds.minY + inset.top - place.minY
        guard covered > 0 || over > 0 else { return }
        list.setContentOffset(CGPoint(x: list.contentOffset.x, y: list.contentOffset.y + (covered > 0 ? covered : -over)),
                              animated: true)
    }

    /// Scrolls the edited field out from under the bars. iOS does the same, but only once the keyboard
    /// is up, and until then the field would be covered.
    private func reveal() {
        if let text = edited.text { return Self.revealLine(of: text) }
        var above = edited.field?.superview
        while let next = above, !(next is UIScrollView) { above = next.superview }
        guard let field = edited.field, field.isFirstResponder, let list = above as? UIScrollView else { return }
        let end = list.bounds.maxY - list.adjustedContentInset.bottom
        let covered = field.convert(field.bounds, to: list).maxY - end
        guard covered > 0 else { return }
        list.setContentOffset(CGPoint(x: list.contentOffset.x, y: list.contentOffset.y + covered), animated: true)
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

/// An invisible view that tells where it is on screen. Unlike SwiftUI's geometry, that is still right
/// after a list has scrolled.
struct ViewMarker: UIViewRepresentable {
    private final class Place { weak var view: UIView? }
    private let place = Place()

    /// Nil while it isn't on screen.
    var view: UIView? { place.view?.window == nil ? nil : place.view }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        place.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { place.view = view }
}
