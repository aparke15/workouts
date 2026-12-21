import SwiftUI
import WorkoutDomain

/// One row for a one-week program or a two-year plan. Only the sheet
/// enumerates weeks. The Workout tab owns the single transient selection.
struct ProgramWeekPicker: View {
    @Environment(\.workoutTheme) private var theme
    @Environment(\.dynamicTypeSize) private var size
    @AccessibilityFocusState private var focused: Bool
    @State private var choosing = false
    let program: TrainingProgram
    let week: Int
    @Binding var selection: WeekSelection?

    private var prefix: String { "week.\(program.program["type"].text ?? "strength")" }
    private var title: String { program.program["name"].text ?? "Program" }

    var body: some View {
        let current = program.progress.currentWeek
        let done = program.progress.completedWeeks
        HStack(spacing: 0) {
            step(-1, enabled: week > 1)
            Button { choosing = true } label: {
                VStack(spacing: 1) {
                    HStack(spacing: 4) {
                        Text("Week \(week)").font(.headline.monospacedDigit())
                        if done.contains(week) {
                            Image(systemName: "checkmark").foregroundStyle(theme.hit)
                        }
                        if !size.isAccessibilitySize { Image(systemName: "chevron.down").font(.caption.bold()) }
                    }
                    if week == current {
                        Text("This week").font(.caption).foregroundStyle(theme.dim)
                    }
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(label(week, current: current, done: done))
            .accessibilityHint("Choose a week of \(title)")
            .accessibilityIdentifier(prefix + ".choose")
            .accessibilityFocused($focused)
            if week != current {
                Button { pick(current) } label: {
                    ViewThatFits(in: .horizontal) {
                        Text("This week").font(.subheadline.bold()).underline().fixedSize()
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .padding(.horizontal, 6)
                    .frame(minWidth: 44, minHeight: 48)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Return to this week, week \(current)")
                .accessibilityIdentifier(prefix + ".current")
            }
            step(1, enabled: week < program.progress.weeks)
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.ink)
        .background(theme.base, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(theme.line).allowsHitTesting(false))
        .sheet(isPresented: $choosing, onDismiss: { focused = true }) {
            NavigationStack {
                grid(current: current, done: done)
                    .navigationTitle("Choose a week").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close", systemImage: "xmark") { choosing = false }
                                .labelStyle(.iconOnly).tint(theme.ink)
                        }
                    }
            }
            // Give long schedules and larger tiles room below the summary.
            .presentationDetents(size.isAccessibilitySize || program.progress.weeks > 12
                                 ? [.large] : [.medium, .large])
        }
    }

    private func label(_ value: Int, current: Int, done: Set<Int>) -> String {
        "Week \(value)" + (value == current ? ", this week" : "") + (done.contains(value) ? ", done" : "")
    }

    private func pick(_ value: Int) {
        selection = WeekSelection(value, in: program)
        if choosing { choosing = false }
        else if selection == nil || value == 1 || value == program.progress.weeks { focused = true }
        else {
            UIAccessibility.post(notification: .announcement,
                                 argument: label(value, current: program.progress.currentWeek, done: program.progress.completedWeeks))
        }
    }

    private func step(_ delta: Int, enabled: Bool) -> some View {
        Button { pick(week + delta) } label: {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                .font(.headline).foregroundStyle(enabled ? theme.ink : theme.dim)
                .frame(width: 46, height: 48).contentShape(Rectangle())
        }
        .disabled(!enabled)
        .accessibilityLabel(delta < 0 ? "Earlier week" : "Later week")
        .accessibilityHint(title)
        .accessibilityIdentifier(prefix + (delta < 0 ? ".earlier" : ".later"))
    }

    private func grid(current: Int, done: Set<Int>) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(title).font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                    Text("Week \(current) of \(program.progress.weeks) · \(done.count) done")
                        .foregroundStyle(theme.dim).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    LazyVGrid(columns: [.init(.adaptive(minimum: size.isAccessibilitySize ? 90 : 51), spacing: 8)], spacing: 8) {
                        ForEach(1...program.progress.weeks, id: \.self) { number in
                            tile(number, current: current, done: done).id(number)
                        }
                    }
                }.padding()
            }
            .background(theme.base).foregroundStyle(theme.ink)
            .onAppear {
                if week > 1 { scroll.scrollTo(week, anchor: .center) }
            }
        }
    }

    private func tile(_ number: Int, current: Int, done: Set<Int>) -> some View {
        let selected = week == number
        return Button { pick(number) } label: {
            VStack(spacing: 1) {
                Text("\(number)").font(.headline.monospacedDigit())
                HStack(spacing: 2) {
                    if number == current { Text("Now") }
                    if done.contains(number) {
                        Image(systemName: "checkmark").foregroundStyle(selected ? theme.onInk : theme.hit)
                    }
                }.font(.caption.bold())
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: size.isAccessibilitySize ? 84 : 56)
            .foregroundStyle(selected ? theme.onInk : theme.ink)
            .background(selected ? theme.ink : theme.panel, in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(number == current ? theme.ink : theme.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label(number, current: current, done: done))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("week.pick.\(number)")
    }
}
