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
    var wrapsName = false
    /// A selection to make, and the text it's for. Otherwise the text field moves its own cursor:
    /// with the typing, and to the end when a button changes the text. Don't keep track of either
    /// here. That drew the field once more with the old text, which lost letters typed quickly.
    @State private var wanted: (text: String, selection: TextSelection)?
    @State private var fieldWidth: CGFloat = 0
    @ScaledMetric(relativeTo: .title2) private var digitSize: CGFloat = 22
    @Environment(\.workoutTheme) private var theme

    /// Never a selection for another text. iOS 18 crashes if it's past the end.
    private var cursor: Binding<TextSelection?> {
        Binding(get: { wanted?.text == text ? wanted?.selection : nil },
                set: { if let made = wanted, made.selection != $0 { wanted = nil } })
    }

    var body: some View {
        let numeric = keyboard == .decimalPad || keyboard == .numberPad
        let shape = RoundedRectangle(cornerRadius: 12)
        TextField(label, text: $text, selection: cursor,
                  prompt: Text(prompt).foregroundColor(theme.dim), axis: wrapsName ? .vertical : nil)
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
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { fieldWidth = $0 }
            .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                if focus.wrappedValue != id {
                    focus.wrappedValue = id
                } else if numeric {
                    placeCaret(at: tap.location.x)
                }
            })
            .accessibilityLabel(label)
            .accessibilityHint(numeric && text.isEmpty ? "Uses \(prompt) if left blank" : "")
            .accessibilityIdentifier(id)
            .onChange(of: text) { old, new in
                if wanted != nil { wanted = nil }
                // A wrapping TextField inserts a newline even for a Done return key.
                // Keep names single-line without changing an imported value on focus.
                guard wrapsName, focus.wrappedValue == id, new.contains(where: \.isNewline),
                      !old.contains(where: \.isNewline) else { return }
                let parts = new.split(whereSeparator: \.isNewline)
                text = parts.joined() == old ? old : parts.joined(separator: " ")
                focus.wrappedValue = nil
            }
            .onChange(of: focus.wrappedValue) { _, current in
                // The text field doesn't report that it lost the focus. The next first tap selects anew.
                if wanted != nil { wanted = nil }
                guard current == id, !text.isEmpty else { return }
                // Let the initiating tap finish placing the insertion point.
                let draft = text
                DispatchQueue.main.async {
                    guard focus.wrappedValue == id, draft == text else { return }
                    wanted = (draft, TextSelection(range: draft.startIndex..<draft.endIndex))
                }
            }
    }

    // A native word tap can snap to the end of the entire number. For a
    // centered draft, use the nearest digit boundary. Leave scrolled text
    // and the standard selection handles to the text field.
    private func placeCaret(at x: CGFloat) {
        let draft = text
        guard !draft.isEmpty, draft.utf8.count <= 32,
              draft.allSatisfy({ $0.isNumber || $0 == "." || $0 == "," }) else { return }
        let font = UIFont.monospacedDigitSystemFont(ofSize: digitSize, weight: .bold)
        func width(_ part: Substring) -> CGFloat {
            (String(part) as NSString).size(withAttributes: [.font: font]).width
        }
        let total = width(draft[...])
        guard total <= fieldWidth - 16 else { return }
        let offset = x - (fieldWidth - total) / 2
        let edges = Array(draft.indices) + [draft.endIndex]
        guard let index = edges.min(by: {
            abs(width(draft[..<$0]) - offset) < abs(width(draft[..<$1]) - offset)
        }) else { return }
        DispatchQueue.main.async {
            guard focus.wrappedValue == id, draft == text else { return }
            wanted = (draft, TextSelection(insertionPoint: index))
        }
    }
}

extension View {
    /// Starts editing on a tap anywhere in this view, which has one text field:
    /// on its label or beside its text too. SwiftUI only reacts on the line of
    /// text, half as high as the 44 points a finger needs. `reach` goes past
    /// the view. The default covers a row of a form up to its edges.
    func editsOnTap(reach: CGFloat = 22) -> some View { modifier(EditOnTap(reach: reach)) }
}

private struct EditOnTap: ViewModifier {
    let reach: CGFloat
    @FocusState private var editing: Bool

    func body(content: Content) -> some View {
        content
            .focused($editing)
            .contentShape(Rectangle().inset(by: -reach))
            // Only taps reach that far. VoiceOver's frame would cover the rows above and below.
            .contentShape(.accessibility, Rectangle())
            .onTapGesture { editing = true }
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
            let layout = size >= .accessibility2 ? AnyLayout(VStackLayout(alignment: .leading))
                                                 : AnyLayout(HStackLayout())
            layout {
                Text(title).font(.subheadline.bold()).foregroundStyle(theme.dim)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Use \(suggestion)") { draft = suggestion }
                    .buttonStyle(WorkoutButtonStyle(variant: .ghost, size: .small, expand: false))
                    .accessibilityLabel("Use \(suggestion) for \(title)")
                    .accessibilityIdentifier("\(id).fill")
            }
            // Allow room for long numeric drafts at the largest text sizes.
            let wide = size >= .accessibility2
            let fields = wide ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            fields {
                if !wide { step(-1) }
                WorkoutField(label: label, id: id, prompt: suggestion, text: $draft,
                             focus: focus, keyboard: keyboard)
                HStack(spacing: 8) {
                    if wide { step(-1) }
                    step(1)
                }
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
