import SwiftUI
import WorkoutDomain
import WorkoutStore

struct ProgramCreation: View {
    @Environment(TrainingModel.self) private var model
    let lineup: ProgramLineup
    @State private var name = TemplateName()
    private struct ShortcutReview: Identifiable {
        let id = UUID()
        let template: BuiltinTemplate
        let lineup: ProgramLineup
        let name, unit: String
    }
    @State private var shortcut: ShortcutReview?
    @State private var pendingDraft: TrainingModel.DraftRoute?
    @State private var weeks = "6"
    @State private var type = ProgramType.strength
    @State private var usingTemplate = false
    @State private var choice: DraftSource?

    // Use the same newest-first order for visible names and VoiceOver.
    static func titles(_ rows: [RecordValue]) -> [RecordKey: String] {
        var result = [RecordKey: String]()
        for (name, group) in Dictionary(grouping: rows, by: { $0["name"].text ?? "Untitled program" }) {
            for (index, row) in group.enumerated() {
                result[row.id] = group.count == 1 ? name : "\(name) (\(index + 1) of \(group.count))"
            }
        }
        return result
    }

    private var source: DraftSource? {
        if usingTemplate { return choice }
        guard let count = Int(weeks), (1...Limits.weeks).contains(count) else { return nil }
        return .scratch(weeks: count, type: type)
    }

    var body: some View {
        if !lineup.drafts.isEmpty {
            let labels = Self.titles(lineup.drafts)
            Section("Not created yet") {
                ForEach(lineup.drafts, id: \.id) { draft in
                    Button("Continue \(labels[draft.id] ?? "draft")") {
                        model.save(draft: .resume(draft.id, lineup))
                    }
                    .accessibilityValue("\(draft["type"].text ?? "strength"), \(draft["weeks"].formatted) weeks")
                }
            }
        }
        Section {
            Text("New program").font(.title.bold()).accessibilityAddTraits(.isHeader)
            Picker("Start from", selection: $usingTemplate) {
                Text("From scratch").tag(false)
                Text("From a template").tag(true)
            }.pickerStyle(.segmented)
            if usingTemplate {
                TemplateBrowserButton(lineup: lineup, oneOff: false, initialName: name)
                template(DraftSource.builtInName, detail: "Built-in · 6 weeks · 5 days", source: .builtIn)
                    .sheet(item: $shortcut, onDismiss: finishShortcut, content: shortcutReview)
                let labels = Self.titles(lineup.templates)
                ForEach(lineup.templates, id: \.id) { row in
                    template(labels[row.id] ?? "Template", name: row["name"].text, detail: "Saved · \(row["weeks"].formatted) weeks",
                             source: .template(row.id))
                }
            }
            TextField("Program name", text: $name.input).submitLabel(.done)
            if !usingTemplate {
                LabeledContent("Weeks") {
                    TextField("Weeks", text: $weeks).multilineTextAlignment(.trailing)
                        .keyboardType(.numberPad).accessibilityIdentifier("draft.weeks")
                }
                if source == nil { Text("Enter 1–\(Limits.weeks) whole weeks.") }
                Picker("Program type", selection: $type) {
                    ForEach(ProgramType.allCases, id: \.self) { type in
                        Text(type.rawValue.capitalized).tag(type)
                    }
                }
                .accessibilityIdentifier("program.type")
            }
            if source == .builtIn {
                Button("Next: start weights", action: reviewFiveDay)
                    .disabled(!name.input.validName || fiveDay == nil)
            } else {
                Button("Next: edit program") {
                    if let source { model.save(draft: .begin(name.input.trimmed, source, lineup)) }
                }.disabled(!name.input.validName || source == nil)
            }
        } footer: {
            Text("Next saves a draft on this iPhone. Choose when to create it and whether to make it current.")
        }
    }

    private func reviewFiveDay() {
        guard let fiveDay, name.input.validName else { return }
        shortcut = ShortcutReview(template: fiveDay, lineup: lineup, name: name.input.trimmed,
                                  unit: model.snapshot?.equipment.unit ?? "lb")
    }

    private func shortcutReview(_ review: ShortcutReview) -> some View {
        NavigationStack {
            TemplateWeights(template: review.template, lineup: review.lineup, unit: review.unit, name: review.name) { weights in
                pendingDraft = .begin(review.name, .catalog(review.template.id, weights: weights), review.lineup)
                shortcut = nil
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back") { shortcut = nil }.accessibilityIdentifier("templates.back")
                }
            }
        }
    }

    // Saving closes the enclosing Programs sheet. Finish dismissing the
    // weights sheet first so the new draft is immediately interactive.
    private func finishShortcut() {
        guard let pendingDraft else { return }
        self.pendingDraft = nil
        model.save(draft: pendingDraft)
    }

    private var fiveDay: BuiltinTemplate? {
        BuiltinTemplate.programs.first { $0.id == "strength-cardio-5" }
    }

    private func template(_ title: String, name original: String? = nil, detail: String, source: DraftSource) -> some View {
        Button {
            name.suggest(original ?? title)
            choice = source
            if source == .builtIn { reviewFiveDay() }
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(title)
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                if choice == source { Image(systemName: "checkmark") }
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.accessibilityLabel(title).accessibilityValue(detail)
            .accessibilityAddTraits(choice == source ? .isSelected : [])
    }
}

struct ProgramDraftView: View {
    @Environment(TrainingModel.self) private var model
    let lineup: ProgramLineup
    let program: TrainingProgram
    @State private var activate = true
    @State private var discard = false
    @State private var confirm = false
    @State private var selected: RecordKey?

    private var id: RecordKey { program.program.id }
    private var name: String { program.program["name"].text ?? "Untitled program" }
    private var type: ProgramType { program.program["type"].text.flatMap(ProgramType.init) ?? .strength }
    private var displacement: String? {
        guard let current = lineup.schedule.current(type) else { return nil }
        let title = ProgramTitles(lineup.schedule)
        var message = "\(title(current)), the current \(type.rawValue) program, will become inactive."
        if let next = lineup.schedule.next(after: current.id) {
            message += " \(title(next)) will leave the queue and become inactive."
        }
        return message + " Existing logs stay saved."
    }

    var body: some View {
        Form {
            Section {
                Text(name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text("New \(type.rawValue) program · Not created yet")
                Button("Rename program") { model.editor = .renameDraft(program.program, lineup) }
                HStack {
                    Text("\(program.progress.weeks) \(program.progress.weeks == 1 ? "week" : "weeks")")
                    Spacer()
                    Button { resize(false) } label: { Image(systemName: "minus").frame(width: 44, height: 44) }
                        .accessibilityLabel("Remove last week").disabled(program.progress.weeks == 1)
                    Button { resize(true) } label: { Image(systemName: "plus").frame(width: 44, height: 44) }
                        .accessibilityLabel("Add week").disabled(program.progress.weeks == Limits.weeks)
                }.buttonStyle(.borderless)
                Button("Add day", systemImage: "plus") { model.editor = .day(id) }
            }
            Section {
                Picker("After creation", selection: $activate) {
                    Text("Make current").tag(true)
                    Text("Keep inactive").tag(false)
                }.pickerStyle(.segmented)
                if activate {
                    Text(displacement ?? "This will be your current \(type.rawValue) program. Other types stay active.")
                } else {
                    Text("Find it under Inactive in Programs. Current programs stay in place.")
                }
                Button("Create program") {
                    if activate && displacement != nil { confirm = true }
                    else { finish(confirmed: false) }
                }.buttonStyle(.borderedProminent)
                Button("Leave draft") { model.save(draft: .leave) }
                    .accessibilityHint("Continue later from New program")
                Button("Discard draft", role: .destructive) { discard = true }
            }
            if !program.progress.days.isEmpty {
                Section("Edit days") {
                    ForEach(program.progress.days, id: \.id) { day in
                        Button {
                            selected = selected == day.id ? nil : day.id
                        } label: {
                            VStack(alignment: .leading) {
                                Text(day["name"].text ?? "Day")
                                if type == .mobility {
                                    let count = program.progress.exercises.filter { $0["dayId"].key == day.id }.count
                                    Text("Mobility · \(count) exercises").font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityAddTraits(selected == day.id ? .isSelected : [])
                    }
                }
                if let day = program.progress.days.first(where: { $0.id == selected }) {
                    DaySection(program: program, day: day, week: 1, context: nil, suggested: false)
                }
            }
        }
        .alert("Discard this draft?", isPresented: $discard) {
            Button("Keep editing", role: .cancel) {}
            Button("Discard", role: .destructive) {
                let key = id, review = lineup
                model.save(draft: .leave) { tx, stamp in
                    try tx.discardDraft(key, reviewing: review, confirmed: true, stamp)
                }
            }
        } message: { Text("Remove \(name) from your drafts? The original template and other programs stay saved.") }
        .alert("Make \(name) current?", isPresented: $confirm) {
            Button("Keep editing", role: .cancel) {}
            Button("Create and make current") { finish(confirmed: true) }
        } message: { Text(displacement ?? "") }
    }

    private func resize(_ adding: Bool) {
        let key = id, review = lineup
        model.save { tx, stamp in try tx.resizeDraft(key, adding: adding, reviewing: review, stamp) }
    }

    private func finish(confirmed: Bool) {
        let key = id, review = lineup, active = activate
        model.save(edit: .finishDraft, draft: .leave) { tx, stamp in
            try tx.finishDraft(key, makeActive: active, reviewing: review, confirmed: confirmed, stamp)
        }
    }
}
