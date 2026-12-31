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
    /// Shows Done above the keyboard while something inside this list or form is being edited.
    /// Goes outside its other bottom bars.
    func keyboardDone(_ identifier: String = "keyboard.done") -> some View {
        modifier(KeyboardDone(identifier: identifier))
    }
}

/// From iOS 26 on, the system's bar above the keyboard is clear. It covers the field being edited
/// and takes the taps around it. There, Done gets a bar that is part of the page, so the page ends
/// above it.
private struct KeyboardDone: ViewModifier {
    let identifier: String
    @FocusState private var typing: Bool
    @Environment(\.workoutTheme) private var theme

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
                .focused($typing)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if typing {
                        HStack {
                            Spacer()
                            button.buttonStyle(WorkoutButtonStyle(variant: .ghost, size: .small, expand: false))
                        }
                        .padding(.horizontal, 8)
                        // As in the system's bar, so the page keeps its room.
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .background(theme.base)
                        .overlay(alignment: .top) { theme.line.frame(height: 1) }
                    }
                }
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
}
