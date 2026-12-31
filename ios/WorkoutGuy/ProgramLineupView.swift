import SwiftUI
import WorkoutDomain
import WorkoutStore
import WorkoutSync

private extension ProgramStatus {
    var label: String {
        switch self {
        case .active: "Current"
        case .next: "Queued"
        case .inactive: "Inactive"
        case .ended: "Ended"
        }
    }
}

struct ProgramTitles {
    // Number same-named imports newest first, like Program files. The
    // same title follows a selection through displacement review.
    private let titles: [RecordKey: String]

    init(_ schedule: ProgramSchedule) {
        var titles = [RecordKey: String]()
        for matches in Dictionary(grouping: schedule.entries, by: { $0.type.rawValue + ":" + $0.name }).values
            where matches.count > 1 {
            let ordered = matches.sorted { $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt > $1.createdAt }
            for (index, entry) in ordered.enumerated() {
                titles[entry.id] = "\(entry.name) (\(index + 1) of \(ordered.count))"
            }
        }
        self.titles = titles
    }

    var isEmpty: Bool { titles.isEmpty }

    func callAsFunction(_ entry: ProgramEntry) -> String { titles[entry.id] ?? entry.name }
}

struct ProgramLineupView: View {
    @Environment(TrainingModel.self) private var model
    @Environment(AccountModel.self) private var account
    let lineup: ProgramLineup
    @Environment(\.workoutTheme) private var theme
    @State private var selection: ProgramEntry?
    @State private var tag: RecordKey?
    @State private var creating = false
    @State private var inputs = ProgramCreation.Inputs()
    @State private var report = false
    @State private var planning = false
    @State private var copyKind: CopyKind?
    @State private var copyName = ""
    @State private var confirmation: ProgramAction?
    @State private var deleting = false

    private enum CopyKind: String { case duplicate = "Duplicate", template = "Save as template" }

    private var schedule: ProgramSchedule { lineup.schedule }
    private var space: CoachingSpace? { account.snapshot.context?.shownSpace?.coaching }
    private var showsTags: Bool { CoachingPolicy.showsTagFilter(in: space) }

    private var filters: [RecordKey] {
        Set(schedule.entries.filter { $0.status != .active }.flatMap(\.tags))
            .filter { $0.string != nil }.sorted()
    }

    private let title: ProgramTitles

    /// With `finished`, opens at that program's next one or its results.
    init(lineup: ProgramLineup, finished: ProgramEntry? = nil, startNext: Bool = false) {
        self.lineup = lineup
        title = ProgramTitles(lineup.schedule)
        _selection = State(initialValue: finished)
        _planning = State(initialValue: finished != nil && startNext)
        _report = State(initialValue: finished != nil && !startNext)
    }

    var body: some View {
        if creating {
            ProgramCreation(lineup: lineup, inputs: $inputs)
        } else if let selected = selection {
            Section {
                Text(title(selected)).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text("\(selected.type.rawValue.capitalized) · \(selected.status.label)")
                if let after = selected.after, let current = schedule.entry(after) {
                    Text("Starts when \(title(current)) ends.")
                }
            }
            if planning {
                NextProgramView(finished: selected, lineup: lineup) { planning = false }
            } else if report {
                ProgramResultsView(entry: selected, lineup: lineup, back: { report = false }, start: { planning = true })
            } else if let copyKind {
                naming(selected, kind: copyKind)
            } else if let confirmation, let result = try? schedule.transition(confirmation, for: selected.id) {
                Section {
                    ForEach(result.displaced) { other in
                        Text("\(title(other)) (\(other.status.label.lowercased())) will become inactive. Its logs stay saved.")
                    }
                    if confirmation == .end {
                        Text("Training will stop for \(title(selected)). Its workouts and logs stay saved.")
                        if let next = result.started { Text("\(title(next)) will become current.") }
                    }
                    Button(confirmation == .end ? "Confirm end" : "Confirm change") {
                        apply(confirmation, to: selected, confirmed: true)
                    }
                    Button("Go back") { self.confirmation = nil }
                } header: { Text("Review changes").foregroundStyle(.themeDim) }
            } else {
                actions(selected)
                Section {
                    if selected.status != .ended, model.canEditPrograms {
                        NavigationLink {
                            ProgramEditingView(id: selected.id, lineup: lineup)
                        } label: {
                            WorkoutActionLabel(title: "Edit program", icon: "pencil")
                        }
                        .accessibilityIdentifier("program.edit.selected")
                    }
                    Button("Program results") { report = true }
                    if selected.status == .ended, model.canEditPrograms {
                        Button("Start next program") { planning = true }
                    }
                }
                if model.canEditPrograms {
                    Section {
                        ForEach([CopyKind.duplicate, .template], id: \.rawValue) { kind in
                            Button(kind.rawValue) {
                                copyName = selected.name + (kind == .duplicate ? " copy" : "")
                                copyKind = kind
                            }
                            .accessibilityHint(kind == .duplicate
                                ? "Name an independent inactive program"
                                : "Keep this structure for future programs")
                        }
                    }
                }
                Button("All programs") { selection = nil }
                if model.canEditPrograms { deletion(selected) }
            }
        } else {
            if model.canEditPrograms {
                Button { creating = true } label: {
                    WorkoutActionLabel(title: "New program", icon: "plus")
                }
                .buttonStyle(WorkoutButtonStyle(variant: .primary))
                .listRowBackground(Color.clear)
            }
            RecentlyDeleted(lineup: lineup)
            if showsTags && !filters.isEmpty {
                Picker("Filter by tag", selection: $tag) {
                    Text("All tags").tag(RecordKey?.none)
                    ForEach(filters, id: \.self) { key in
                        Text(key.string ?? "").tag(Optional(key))
                    }
                }
                .accessibilityIdentifier("program.filter")
                .accessibilityHint("Current programs always stay visible")
            }
            if !title.isEmpty {
                Text("Programs with the same name and type are numbered newest first.")
                    .font(.footnote).foregroundStyle(.themeDim)
            }
            ForEach([ProgramStatus.active, .next, .inactive, .ended], id: \.self) { status in
                let entries = status == .active ? schedule.current : schedule.entries.filter { entry in
                    entry.status == status && (!showsTags || (tag.map { entry.tags.contains($0) } ?? true))
                }
                if !entries.isEmpty {
                    Section {
                        ForEach(entries) { entry in
                            Button { selection = entry } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(title(entry)).font(.headline).foregroundStyle(theme.ink)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Text(entry.type.rawValue.capitalized).foregroundStyle(theme.dim)
                                        if showsTags && !entry.tags.isEmpty {
                                            Text(entry.tags.compactMap(\.string).joined(separator: " · "))
                                                .font(.subheadline).foregroundStyle(theme.dim)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(.themeDim).accessibilityHidden(true)
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(status.label) \(entry.type.rawValue) program, \(title(entry))")
                            .accessibilityValue(showsTags ? entry.tags.compactMap(\.string).joined(separator: ", ") : "")
                        }
                    } header: {
                        Text(status.label).foregroundStyle(theme.dim)
                    }
                }
            }
        }
    }

    private func deletion(_ entry: ProgramEntry) -> some View {
        Section {
            Button("Delete program", role: .destructive) {
                if lineup.hasTraining(entry.id) { deleting = true }
                else { remove(entry, confirmed: false) }
            }
            .buttonStyle(WorkoutButtonStyle(variant: .danger))
            .accessibilityHint("Delete \(title(entry)), \(entry.type.rawValue)")
            .alert("Delete \(title(entry))?", isPresented: $deleting) {
                Button("Delete", role: .destructive) { remove(entry, confirmed: true) }
                Button("Cancel", role: .cancel) {}
            } message: {
                let advice = entry.status == .active ? " To keep them visible, end the program instead." : ""
                let locations = CoachingCopy.programDeletionLocations(in: space)
                Text("\(entry.type.rawValue.capitalized) · \(entry.status.label)\nWorkouts and logged sets will disappear from \(locations).\(advice) You can restore this program from Recently deleted for 30 days.")
            }
        }
    }

    private func remove(_ entry: ProgramEntry, confirmed: Bool) {
        model.save(draft: .recovery(.delete(entry.id, confirmed: confirmed), title: title(entry), reviewing: lineup))
    }

    private func naming(_ entry: ProgramEntry, kind: CopyKind) -> some View {
        let template = kind == .template
        let name = ProgramCopyName(copyName)
        return Section {
            TextField(template ? "Template name" : "Program name", text: $copyName)
                .submitLabel(.done).editsOnTap()
            if let name, name.trimmed.utf16.count > Limits.name {
                if let title = name.stored.string {
                    Text("Saved name: \(title)").foregroundStyle(.themeDim)
                } else {
                    Text("Shorten the name to avoid splitting a character at the name limit.")
                }
            }
            Text(template
                 ? "Use it later in New program under From a template."
                 : "Find it under Inactive in Programs. Your current program stays in place.")
            Text("Starts at week 1 with starting weights and manual goals. Workouts, logs and temporary swaps stay with the original.")
            Button("Save") {
                guard let name else { return }
                model.save(draft: .copy(entry.id, name: name, asTemplate: template, reviewing: lineup))
            }
            .disabled(name?.stored.string == nil)
            .accessibilityHint(template ? "Save this template" : "Save this inactive program")
            Button("Go back") { copyKind = nil }
        } header: { Text(kind.rawValue).foregroundStyle(.themeDim) }
    }

    @ViewBuilder private func actions(_ entry: ProgramEntry) -> some View {
        let current = schedule.current(entry.type)
        Section {
            switch entry.status {
            case .active:
                if let next = schedule.next(after: entry.id) { Text("Queued next · \(title(next))") }
                Button("End program") { confirmation = .end }
            case .next, .inactive:
                Button(entry.status == .next ? "Start it now" : "Make current") { apply(.makeCurrent, to: entry) }
                if entry.status == .next {
                    Button("Take out of queue") { apply(.unqueue, to: entry) }
                } else if let current {
                    Button("Queue after \(title(current))") { apply(.queue, to: entry) }
                }
            case .ended:
                Text(current == nil ? "Reopen as current." : "Reopen as inactive. Your current program stays in place.")
                Button("Reopen program") { apply(.reopen, to: entry) }
            }
        }
    }

    private func apply(_ action: ProgramAction, to entry: ProgramEntry, confirmed: Bool = false) {
        if !confirmed, let change = try? schedule.transition(action, for: entry.id), !change.displaced.isEmpty {
            confirmation = action
            return
        }
        let review = lineup
        model.save { tx, stamp in
            try tx.changeProgram(entry.id, action: action, reviewing: review, confirmed: confirmed, stamp)
        }
    }
}
