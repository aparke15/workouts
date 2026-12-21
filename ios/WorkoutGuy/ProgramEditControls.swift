import SwiftUI
import WorkoutDomain
import WorkoutStore

struct ProgramLengthControls: View {
    @Environment(\.workoutTheme) private var theme
    @Binding var edit: ProgramEdit

    private var cycles: Int {
        if case .addCycles(let value) = edit.length { return value }
        return 0
    }

    var body: some View {
        let total = edit.weeks ?? edit.initialWeeks
        VStack(alignment: .leading, spacing: 12) {
            if cycles == 0 {
                HStack(spacing: 6) {
                    Button("Remove last week", systemImage: "minus") { edit.length = .weeks(total - 1) }
                        .disabled(total <= 1).accessibilityIdentifier("edit.weeks.minus")
                    Text("\(total) \(total == 1 ? "week" : "weeks")")
                        .font(.title3.bold().monospacedDigit())
                        .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                        .accessibilityIdentifier("edit.weeks.total")
                    Button("Add week", systemImage: "plus") { edit.length = .weeks(total + 1) }
                        .disabled(total == Limits.weeks).accessibilityIdentifier("edit.weeks.plus")
                }
                .buttonStyle(WorkoutButtonStyle(variant: .secondary, expand: false)).labelStyle(.iconOnly)
                if total < edit.initialWeeks {
                    Text("Later logged sets stay in history. Unlogged plans in those weeks will be removed.")
                        .font(.subheadline).foregroundStyle(theme.dim)
                } else if total > edit.initialWeeks {
                    Text("New weeks use the last week’s set counts.").font(.subheadline).foregroundStyle(theme.dim)
                } else if edit.maxCycles > 0 {
                    Button {
                        edit.length = .addCycles(1)
                    } label: {
                        WorkoutActionLabel(title: "Add a cycle (+\(edit.cycle) \(edit.cycle == 1 ? "week" : "weeks"))",
                                           icon: "repeat")
                    }
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small))
                    .accessibilityIdentifier("edit.cycle.add")
                }
            } else {
                HStack(spacing: 6) {
                    Button("Fewer cycles", systemImage: "minus") {
                        edit.length = cycles > 1 ? .addCycles(cycles - 1) : .weeks(edit.initialWeeks)
                    }.accessibilityIdentifier("edit.cycle.minus")
                    Text("\(cycles) more \(cycles == 1 ? "cycle" : "cycles")")
                        .font(.headline.monospacedDigit())
                        .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                    Button("More cycles", systemImage: "plus") { edit.length = .addCycles(cycles + 1) }
                        .disabled(cycles >= edit.maxCycles).accessibilityIdentifier("edit.cycle.plus")
                }
                .buttonStyle(WorkoutButtonStyle(variant: .secondary, expand: false)).labelStyle(.iconOnly)
                Text("\(total) weeks total").font(.headline).accessibilityIdentifier("edit.weeks.total")
                Text("Repeat the set counts from each \(edit.cycle)-week cycle. Goals keep progressing from your logs.")
                    .font(.subheadline).foregroundStyle(theme.dim)
            }
            if total != edit.initialWeeks {
                Button("Reset length") { edit.length = .weeks(edit.initialWeeks) }
                    .buttonStyle(WorkoutButtonStyle(variant: .ghost, size: .small))
                    .accessibilityIdentifier("edit.weeks.reset")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct ProgramNotesField: View {
    let label: String
    let id: String
    @Binding var notes: String
    let focus: FocusState<String?>.Binding
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        TextField(label, text: $notes, prompt: Text("Optional").foregroundColor(theme.dim), axis: .vertical)
            .lineLimit(3...9).textFieldStyle(.plain)
            .focused(focus, equals: id)
            .foregroundStyle(theme.ink).tint(theme.ink)
            .padding(10).frame(minHeight: 72, alignment: .topLeading)
            .background(theme.base, in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(focus.wrappedValue == id ? theme.ink : theme.dim))
            .contentShape(Rectangle())
            .accessibilityLabel(label).accessibilityIdentifier(id)
        if notes.utf16.count > Limits.notes {
            Text("Notes can contain up to \(Limits.notes) characters.").foregroundStyle(theme.bad)
        }
    }
}

/// A drag and the two explicit buttons change the same proposed order.
/// Keep the row label independent of its controls for VoiceOver.
struct ReorderRow<Content: View>: View {
    let name: String
    let id: String
    let first, last: Bool
    let move: (Int) -> Void
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let layout = size.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            content.frame(maxWidth: .infinity, alignment: .leading)
            if !(first && last) {
                HStack(spacing: 6) {
                    Button { move(-1) } label: { Image(systemName: "arrow.up") }
                        .accessibilityLabel("Move \(name) up").disabled(first)
                        .accessibilityIdentifier(id + ".up")
                    Button { move(1) } label: { Image(systemName: "arrow.down") }
                        .accessibilityLabel("Move \(name) down").disabled(last)
                        .accessibilityIdentifier(id + ".down")
                }
                .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small, expand: false))
            }
        }
    }
}
