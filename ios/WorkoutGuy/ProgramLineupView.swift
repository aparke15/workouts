import SwiftUI
import WorkoutDomain
import WorkoutStore

struct ProgramCreation: View {
    @Environment(TrainingModel.self) private var model
    let lineup: ProgramLineup
    @State private var name = ""
    @State private var weeks = 4
    @State private var type = ProgramType.strength
    @State private var makeCurrent = true

    var body: some View {
        let current = lineup.schedule.current(type)
        Section {
            Text("New program").font(.title.bold()).accessibilityAddTraits(.isHeader)
            TextField("Program name", text: $name).submitLabel(.done)
            Stepper("\(weeks) weeks", value: $weeks, in: 1...Limits.weeks)
            Picker("Program type", selection: $type) {
                ForEach(ProgramType.allCases, id: \.self) { type in
                    Text(type.rawValue.capitalized).tag(type)
                }
            }
            .accessibilityIdentifier("program.type")
            if current == nil {
                Toggle("Make current", isOn: $makeCurrent)
            }
            Button("Create program") {
                let title = name.trimmed, length = weeks, category = type, activate = makeCurrent && current == nil
                let review = lineup
                model.save { tx, stamp in
                    try tx.checkLineup(review)
                    let id = try tx.createProgram(name: title, weeks: length, type: category, stamp)
                    if activate { try tx.activate(id, stamp) }
                }
            }
            .disabled(!name.validName)
        } footer: {
            if let current {
                Text("Saved as inactive. Open Programs to queue it after \(current.name) or make it current.")
            } else {
                Text("Current programs of different types run alongside each other. Saved on this iPhone.")
            }
        }
    }
}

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

struct ProgramLineupView: View {
    @Environment(TrainingModel.self) private var model
    let lineup: ProgramLineup
    @State private var selection: ProgramEntry?
    @State private var creating = false
    @State private var confirmation: ProgramAction?

    private var schedule: ProgramSchedule { lineup.schedule }

    // Number same-named imports newest first, like Program files. The
    // same title follows a selection through displacement review.
    private let titles: [RecordKey: String]

    init(lineup: ProgramLineup) {
        self.lineup = lineup
        var titles = [RecordKey: String]()
        for matches in Dictionary(grouping: lineup.schedule.entries, by: { $0.type.rawValue + ":" + $0.name }).values
            where matches.count > 1 {
            let ordered = matches.sorted { $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt > $1.createdAt }
            for (index, entry) in ordered.enumerated() {
                titles[entry.id] = "\(entry.name) (\(index + 1) of \(ordered.count))"
            }
        }
        self.titles = titles
    }

    private func title(_ entry: ProgramEntry) -> String { titles[entry.id] ?? entry.name }

    var body: some View {
        if creating {
            ProgramCreation(lineup: lineup)
        } else if let selected = selection {
            Section {
                Text(title(selected)).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text("\(selected.type.rawValue.capitalized) · \(selected.status.label)")
                if let after = selected.after, let current = schedule.entry(after) {
                    Text("Starts when \(title(current)) ends.")
                }
            }
            if let confirmation, let result = try? schedule.transition(confirmation, for: selected.id) {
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
                } header: { Text("Review changes") }
            } else {
                actions(selected)
                Button("All programs") { selection = nil }
            }
        } else {
            Button("New program", systemImage: "plus") { creating = true }
            if !titles.isEmpty {
                Text("Programs with the same name and type are numbered newest first.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach([ProgramStatus.active, .next, .inactive, .ended], id: \.self) { status in
                let entries = status == .active ? schedule.current : schedule.entries.filter { $0.status == status }
                if !entries.isEmpty {
                    Section(status.label) {
                        ForEach(entries) { entry in
                            Button { selection = entry } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(title(entry)).font(.headline)
                                    Text(entry.type.rawValue.capitalized).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .accessibilityLabel("\(status.label) \(entry.type.rawValue) program, \(title(entry))")
                        }
                    }
                }
            }
        }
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
