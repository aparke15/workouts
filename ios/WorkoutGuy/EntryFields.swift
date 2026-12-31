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
    func keyboardDone(_ identifier: String = "keyboard.done") -> some View {
        modifier(KeyboardDone(identifier: identifier))
    }
}

/// From iOS 26 on, the system's bar above the keyboard is clear. It covers the field being edited
/// and takes the taps around it. There, Done gets a bar that is part of the page, so the page ends
/// above it. A hardware keyboard needs no bar.
private struct KeyboardDone: ViewModifier {
    let identifier: String
    @State private var open = false
    /// The keyboard is for a field on this page, not for one in a sheet above it.
    @State private var here = false
    @State private var marker = PageMarker()
    @State private var height: CGFloat = 0
    @Environment(\.workoutTheme) private var theme

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            let shown = open && here, room = shown ? height : 0
            content
                .background { marker }
                .onReceive(posts(UITextField.textDidBeginEditingNotification)) { here = marker.page(has: $0.object) }
                .onReceive(posts(UITextView.textDidBeginEditingNotification)) { here = marker.page(has: $0.object) }
                .onReceive(posts(UIResponder.keyboardWillChangeFrameNotification)) { post in
                    let keyboard = post.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                    open = marker.window.map { $0.bounds.maxY - (keyboard?.minY ?? .infinity) > 100 } ?? false
                }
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
                    }
                }
                // The Undo notice stays above it.
                .transformPreference(BottomBarHeight.self) { $0 += room }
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

    private func posts(_ name: Notification.Name) -> NotificationCenter.Publisher {
        NotificationCenter.default.publisher(for: name)
    }
}

/// An empty view that knows which page it is on: a screen of a navigation stack, a sheet or the app's root.
private struct PageMarker: UIViewRepresentable {
    private final class Place { weak var view: UIView? }
    private let place = Place()

    var window: UIWindow? { place.view?.window }

    func page(has field: Any?) -> Bool {
        var above: UIResponder? = place.view
        while let next = above, !(next is UIViewController) { above = next.next }
        guard let page = (above as? UIViewController)?.view, let field = field as? UIView else { return false }
        return field.isDescendant(of: page)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        place.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { place.view = view }
}
