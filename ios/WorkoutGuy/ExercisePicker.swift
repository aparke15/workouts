import SwiftUI
import WorkoutDomain

// The exercise library under a name field. It only suggests: the field stays free
// text, and nothing here saves or changes anything but the name it is asked to fill.

/// Rows to put right after an exercise name field: suggestions for what is typed, and what the
/// library knows once the text names one of its exercises.
struct LibraryHelp: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let match: LibraryMatch
    /// Offered while nothing is typed, such as exercises similar to the one being swapped.
    var similar: [LibraryEntry] = []
    /// The form's own metric. A suggestion logged another way says so.
    var metric: String?
    var headingStyle = AnyShapeStyle(.themeDim)
    @Binding var showCues: Bool
    let pick: (LibraryEntry) -> Void

    var body: some View {
        if !match.suggestions.isEmpty {
            LibrarySuggestions(title: "Suggestions", entries: match.suggestions, metric: metric, headingStyle: headingStyle, pick: pick)
        } else if !similar.isEmpty {
            LibrarySuggestions(title: "Similar exercises", entries: similar, headingStyle: headingStyle, pick: pick)
        }
        if let entry = match.entry {
            VStack(alignment: .leading, spacing: 8) {
                if match.exact, !entry.summary.isEmpty {
                    Text(entry.summary).font(.subheadline).foregroundStyle(.themeDim)
                        .accessibilityLabel("Works \(entry.summary)")
                }
                if match.exact, entry.pending {
                    Text("Waiting for review").font(.subheadline).foregroundStyle(.themeDim)
                        .accessibilityIdentifier("library.pending")
                }
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading))
                                                         : AnyLayout(HStackLayout(spacing: 16))
                layout {
                    if !entry.cues.isEmpty {
                        CoachingCues(exercise: entry.name, lines: entry.cues, expanded: $showCues)
                    }
                    ExerciseGuideButton(name: entry.name, identifier: "guide.library")
                        .fixedSize(horizontal: true, vertical: false)
                }
                // With a how-to, the link is under it.
                if match.exact, entry.canReport, entry.shared?.howTo == nil { ReportProblemLink(about: entry) }
            }
        }
    }
}

/// Library exercises to pick from, as one row. Side by side at ordinary text sizes so the
/// rest of the form keeps its place above the keyboard. Stacked at accessibility sizes.
struct LibrarySuggestions: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let entries: [LibraryEntry]
    var metric: String?
    let headingStyle: AnyShapeStyle
    let pick: (LibraryEntry) -> Void

    private func caption(_ entry: LibraryEntry) -> String? {
        if entry.pending { return "Waiting for review" }
        guard let metric, entry.metric != metric else { return nil }
        return switch PhoneMetric(rawValue: entry.metric) {
        case .weighted: "Weight and reps"
        case .repsOnly: "Reps only"
        case .time: "Time"
        default: nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(headingStyle)
                .accessibilityAddTraits(.isHeader)
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) { buttons }
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) { buttons }
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private var buttons: some View {
        ForEach(entries) { entry in
            HStack(spacing: 4) {
                Button {
                    pick(entry)
                } label: {
                    // With the bordered style's own padding this is a 44-point target.
                    VStack(spacing: 0) {
                        Text(entry.name)
                        if let caption = caption(entry) { Text(caption).font(.caption) }
                    }
                    .frame(minHeight: 30)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .accessibilityLabel(entry.name)
                .accessibilityValue([entry.summary, caption(entry) ?? ""]
                    .filter { !$0.isEmpty }.joined(separator: ". "))
                .accessibilityHint("Fills in this name")
                ExerciseGuideButton(name: entry.name, identifier: "guide.suggestion.\(entry.id)", compact: true)
            }
        }
    }
}

/// General cues for a library exercise, closed until asked for so the rows around it stay put.
struct CoachingCues: View {
    let exercise: String
    let lines: [String]
    @Binding var expanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                expanded.toggle()
            } label: {
                HStack {
                    Text("Coaching cues")
                    Spacer()
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.footnote.weight(.semibold)).foregroundStyle(.themeDim)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityHint("General cues for \(exercise)")
            if expanded {
                ForEach(lines, id: \.self) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(.themeDim).accessibilityHidden(true)
                        Text(line).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text("General guidance for \(exercise). Your own notes come first.")
                    .font(.footnote).foregroundStyle(.themeDim)
            }
        }
    }
}

/// Under the set being logged: the exercise's own notes, or failing that the library's cues.
struct ExerciseGuidanceRow: View {
    @Environment(TrainingModel.self) private var model
    let exercise: RecordValue

    var body: some View {
        switch model.library.guidance(for: exercise) {
        case .notes(let text):
            VStack(alignment: .leading, spacing: 4) {
                Text("Exercise notes").font(.footnote.weight(.semibold)).foregroundStyle(.themeDim)
                    .accessibilityAddTraits(.isHeader)
                Text(text).fixedSize(horizontal: false, vertical: true)
            }
        case .cues(let name, let lines):
            // Stays open from set to set and across exercises with the same name, until closed.
            CoachingCues(exercise: name, lines: lines, expanded: Binding(
                get: { model.openCues.contains(name) },
                set: { open in
                    if open { model.openCues.insert(name) } else { model.openCues.remove(name) }
                }))
        case nil:
            EmptyView()
        }
        if exercise["metric"] != "interval", let name = exercise["name"].text,
           model.library.find(name) != nil {
            ExerciseGuideButton(name: name, identifier: "guide.workout", fullRow: true)
        }
    }
}
