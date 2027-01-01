import SwiftUI
import WorkoutDomain

/// What goes to the shared library with a new exercise (web ShareChoice). On
/// until the person turns it off, with nothing picked.
struct ShareChoice: Equatable {
    var share = true
    var pick = MusclePick()
    var equipment = [String]()
    var howTo = HowToDraft()

    /// Nil for a timer, or when the person chose not to share. A how-to that
    /// isn't valid is left out and never holds back the exercise.
    func suggestion(name: String, metric: PhoneMetric) -> LibrarySuggestion? {
        guard share, metric != .interval else { return nil }
        return LibrarySuggestion(name: name, metric: metric.rawValue, pick: pick, equipment: equipment, howTo: howTo.howTo)
    }
}

/// Rows for the new-exercise form while the name isn't in the library yet
/// (web ShareToLibrary).
struct ShareToLibrary: View {
    @Binding var choice: ShareChoice
    @State private var writing = false
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Add to the shared exercise library", isOn: $choice.share)
                .accessibilityIdentifier("share.toggle")
            Text("Others see it after review. Only the name, how it’s logged and what you pick below are shared, never your sets or who added it.")
                .font(.footnote).foregroundStyle(theme.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        if choice.share {
            ChoiceChips(title: "Muscles worked (optional)", id: "share.muscle", options: muscles,
                        chosen: choice.pick.muscles, limit: SharedLibrary.maxMuscles) { choice.pick.toggle($0) }
            if choice.pick.muscles.count > 1 {
                ChoiceChips(title: "Main ones (a set counts in full for these, half for the rest)", id: "share.main",
                            options: choice.pick.muscles, chosen: choice.pick.main,
                            limit: SharedLibrary.maxMuscles) { choice.pick.toggleMain($0) }
            }
            ChoiceChips(title: "Equipment (optional)", id: "share.equipment", options: SharedLibrary.equipment,
                        chosen: choice.equipment, limit: SharedLibrary.maxEquipment) { item in
                if choice.equipment.contains(item) {
                    choice.equipment.removeAll { $0 == item }
                } else {
                    choice.equipment.append(item)
                }
            }
            Button {
                writing.toggle()
            } label: {
                HStack {
                    Text("Add a how-to (optional)")
                    Spacer()
                    Image(systemName: writing ? "chevron.down" : "chevron.right")
                        .font(.footnote.weight(.semibold)).foregroundStyle(theme.dim).accessibilityHidden(true)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityValue(writing ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("share.howTo")
            if writing { HowToFields(draft: $choice.howTo) }
        }
    }

    // "Shoulders" says less than the three delts, so it is only there to take off again.
    private var muscles: [String] {
        SharedLibrary.muscles.filter { $0 != "shoulders" || choice.pick.muscles.contains($0) }
    }
}

/// Several of a fixed list, up to a limit.
private struct ChoiceChips: View {
    let title: String
    let id: String
    let options: [String]
    let chosen: [String]
    let limit: Int
    let toggle: (String) -> Void
    @Environment(\.workoutTheme) private var theme
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.bold()).foregroundStyle(theme.dim)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: size.isAccessibilitySize ? [GridItem(.flexible())]
                                                       : [GridItem(.adaptive(minimum: 98), spacing: 6)], spacing: 6) {
                ForEach(options, id: \.self) { option in
                    let on = chosen.contains(option)
                    Button { toggle(option) } label: {
                        Text(option).font(.subheadline.weight(on ? .bold : .regular))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 4)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(on ? theme.onInk : theme.ink)
                            .background(on ? theme.ink : theme.raised, in: .rect(cornerRadius: 10))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .disabled(!on && chosen.count >= limit)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityIdentifier("\(id).\(option)")
                }
            }
        }
        .padding(.vertical, 4)
    }
}

private struct HowToFields: View {
    @Binding var draft: HowToDraft
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        Text("Everyone will see this once it’s approved. Write it in your own words.")
            .font(.footnote).foregroundStyle(theme.dim)
        ForEach(HowTo.Section.allCases, id: \.self) { section in
            let count = draft.lines(section).count
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(Self.label(section)).bold()
                    Spacer()
                    Text("\(count)/\(section.limit) lines")
                        .foregroundStyle(count > section.limit ? theme.bad : theme.dim)
                }
                .font(.subheadline)
                TextField(Self.label(section), text: $draft[section], prompt: Text(Self.prompt(section)), axis: .vertical)
                    .lineLimit(2...6)
                    .accessibilityLabel("How-to: \(Self.label(section))")
                    .accessibilityIdentifier("share.howTo.\(section.rawValue)")
            }.editsOnTap()
        }
        if let problem = draft.problem {
            Text(Self.message(problem) + " Until then, the exercise is shared without it.")
                .font(.footnote).foregroundStyle(theme.bad)
                .accessibilityIdentifier("share.howTo.problem")
        }
    }

    static func label(_ section: HowTo.Section) -> String {
        switch section {
        case .setup: "Set up"
        case .steps: "Do it"
        case .cues: "Cues"
        case .mistakes: "Mistakes"
        }
    }

    private static func prompt(_ section: HowTo.Section) -> String {
        switch section {
        case .setup: "Where you stand or sit, grip, station setup (one per line)"
        case .steps: "The movement, one line per step"
        case .cues: "Short reminders, one per line"
        case .mistakes: "Common mistakes and how to fix them, one per line"
        }
    }

    static func message(_ problem: HowToDraft.Problem) -> String {
        switch problem {
        case .tooManyLines(let section): "Use at most \(section.limit) lines for \(label(section))."
        case .longLine: "Keep each line to \(HowTo.lineLimit) characters or fewer."
        case .notPlainText: "Use plain text only."
        case .link: "Leave out links."
        case .tooLong: "Use at most \(HowTo.totalLimit) characters in all."
        }
    }
}
