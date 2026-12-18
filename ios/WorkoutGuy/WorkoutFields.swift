import SwiftUI

/// Bind the raw draft. A placeholder describes the fallback, but accepting
/// focus alone must never turn it into an edit.
struct WorkoutField: View {
    let label: String
    let id: String
    let prompt: String
    @Binding var text: String
    let focus: FocusState<String?>.Binding
    var keyboard: UIKeyboardType = .default
    @State private var selection: TextSelection?
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        let numeric = keyboard == .decimalPad || keyboard == .numberPad
        let shape = RoundedRectangle(cornerRadius: 12)
        TextField(label, text: $text, selection: $selection, prompt: Text(prompt).foregroundColor(theme.dim))
            .textFieldStyle(.plain)
            .keyboardType(keyboard)
            .font(numeric ? .title2.bold().monospacedDigit() : .body)
            .multilineTextAlignment(numeric ? .center : .leading)
            .foregroundStyle(theme.ink)
            .tint(theme.ink)
            .focused(focus, equals: id)
            .padding(.horizontal, 8)
            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 48)
            .background(theme.base, in: shape)
            .overlay(shape.strokeBorder(focus.wrappedValue == id ? theme.ink : theme.dim))
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded {
                if focus.wrappedValue != id { focus.wrappedValue = id }
            })
            .accessibilityLabel(label)
            .accessibilityHint(numeric && text.isEmpty ? "Uses \(prompt) if left blank" : "")
            .accessibilityIdentifier(id)
            .onChange(of: focus.wrappedValue) { _, current in
                guard current == id, !text.isEmpty else { return }
                // Let the initiating tap finish placing the insertion point.
                let draft = text
                DispatchQueue.main.async {
                    guard focus.wrappedValue == id, draft == text else { return }
                    selection = TextSelection(range: draft.startIndex..<draft.endIndex)
                }
            }
    }
}

/// A set row edits only its own draft. Validation, rounding and the value
/// used when the draft is blank belong to the caller.
struct WorkoutSetRow: View {
    let title: String
    let label: String
    let id: String
    let suggestion: String
    @Binding var draft: String
    let focus: FocusState<String?>.Binding
    let keyboard: UIKeyboardType
    let adjust: (Int) -> Void
    @Environment(\.workoutTheme) private var theme
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(spacing: 4) {
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading))
                                                 : AnyLayout(HStackLayout())
            layout {
                Text(title).font(.subheadline.bold()).foregroundStyle(theme.dim)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Use \(suggestion)") { draft = suggestion }
                    .buttonStyle(WorkoutButtonStyle(variant: .ghost, size: .small, expand: false))
                    .accessibilityLabel("Use \(suggestion) for \(title)")
                    .accessibilityIdentifier("\(id).fill")
            }
            HStack(spacing: 8) {
                step(-1)
                WorkoutField(label: label, id: id, prompt: suggestion, text: $draft,
                             focus: focus, keyboard: keyboard)
                step(1)
            }
        }
    }

    private func step(_ sign: Int) -> some View {
        Button { adjust(sign) } label: {
            Image(systemName: sign > 0 ? "plus" : "minus").frame(minWidth: 20)
        }
        .buttonStyle(WorkoutButtonStyle(variant: .secondary, expand: false))
        .accessibilityLabel((sign > 0 ? "Increase " : "Decrease ") + title.lowercased())
        .accessibilityIdentifier(id + (sign > 0 ? ".increase" : ".decrease"))
    }
}
