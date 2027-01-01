import SwiftUI
import WorkoutDomain
import WorkoutStore

struct ProgramCreation: View {
    @Environment(TrainingModel.self) private var model
    let lineup: ProgramLineup
    struct Inputs {
        var name = TemplateName()
        var weeks = "6"
        var type = ProgramType.strength
        var usingTemplate = false
        var choice: DraftSource?
    }
    @Binding var inputs: Inputs
    private struct ShortcutReview: Identifiable {
        let id = UUID()
        let template: BuiltinTemplate
        let lineup: ProgramLineup
        let name, unit: String
    }
    @State private var shortcut: ShortcutReview?
    @State private var pendingDraft: TrainingModel.DraftRoute?
    var cardScroll: Binding<ScrollPosition>?
    private var onCard: Bool { cardScroll != nil }

    private enum Input { case name, weeks }
    private struct Viewport: Equatable {
        let size: CGSize
        let buttonBottom: CGFloat
    }

    @FocusState private var editing: Input?
    @State private var nameRow = CGRect.zero
    @State private var weeksRow = CGRect.zero
    @Environment(\.dynamicTypeSize) private var size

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
        if inputs.usingTemplate { return inputs.choice }
        guard let count = Int(inputs.weeks), (1...Limits.weeks).contains(count) else { return nil }
        return .scratch(weeks: count, type: inputs.type)
    }

    var body: some View {
        if !onCard { DraftResumeButtons(lineup: lineup) }
        Section {
            Text("New program").font(.title.bold()).accessibilityAddTraits(.isHeader)
            Picker("Start from", selection: $inputs.usingTemplate) {
                Text("From scratch").tag(false)
                Text("From a template").tag(true)
            }.pickerStyle(.segmented)
            if inputs.usingTemplate {
                TemplateBrowserButton(lineup: lineup, oneOff: false, initialName: inputs.name)
                template(DraftSource.builtInName, detail: "Built-in · 6 weeks · 5 days", source: .builtIn)
                    .sheet(item: $shortcut, onDismiss: finishShortcut, content: shortcutReview)
                let labels = Self.titles(lineup.templates)
                ForEach(lineup.templates, id: \.id) { row in
                    template(labels[row.id] ?? "Template", name: row["name"].text, detail: "Saved · \(row["weeks"].formatted) weeks",
                             source: .template(row.id))
                }
            }
            let nameField = TextField(onCard ? "" : "Program name", text: $inputs.name.input)
                .submitLabel(.done)
                .focused($editing, equals: .name)
                .modifier(DraftField(onCard: onCard))
            if onCard {
                LabeledContent("Program name") { nameField }
                    .editsOnTap(reach: 0)
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .named("program.form"))
                    } action: { nameRow = $0 }
            } else { nameField.editsOnTap() }
            if !inputs.usingTemplate {
                LabeledContent("Weeks") {
                    TextField("Weeks", text: $inputs.weeks).multilineTextAlignment(.trailing)
                        .keyboardType(.numberPad).accessibilityIdentifier("draft.weeks")
                        .focused($editing, equals: .weeks)
                        .modifier(DraftField(onCard: onCard))
                }
                .editsOnTap(reach: onCard ? 0 : 22)
                .onGeometryChange(for: CGRect.self) { [onCard] geometry in
                    onCard ? geometry.frame(in: .named("program.form")) : .zero
                } action: { weeksRow = $0 }
                if source == nil { Text("Enter 1–\(Limits.weeks) whole weeks.") }
                let picker = Picker("Program type", selection: $inputs.type) {
                    ForEach(ProgramType.allCases, id: \.self) { type in
                        Text(type.rawValue.capitalized).tag(type)
                    }
                }
                .accessibilityIdentifier("program.type")
                if onCard {
                    let layout = size.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                        : AnyLayout(HStackLayout())
                    layout {
                        Text("Program type")
                        if !size.isAccessibilitySize { Spacer() }
                        picker.labelsHidden().buttonStyle(.plain)
                            .frame(minHeight: 44)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else { picker }
            }
            let next = Button(source == .builtIn ? "Next: start weights" : "Next: edit program") {
                guard let source else { return }
                if source == .builtIn { reviewFiveDay() }
                else { model.save(draft: .begin(inputs.name.input.trimmed, source, lineup)) }
            }
            .disabled(!inputs.name.input.validName || source == nil || (source == .builtIn && fiveDay == nil))
            if let cardScroll {
                next.buttonStyle(CreationButtonStyle())
                    .onGeometryChange(for: Viewport.self) { geometry in
                        // Content coordinates remain stable during ordinary scrolling.
                        Viewport(size: geometry.bounds(of: .scrollView)?.size ?? .zero,
                                 buttonBottom: geometry.frame(in: .named("program.form")).maxY)
                    } action: { old, new in
                        let height = new.size.height
                        guard let editing, old.size.width == new.size.width,
                              height > 0, height < old.size.height else { return }
                        let input = editing == .name ? nameRow : weeksRow
                        guard !input.isEmpty else { return }
                        // Reveal Next only when the entire focused row fits above it.
                        let offset = new.buttonBottom - height
                        let target = offset <= input.minY ? offset : input.midY - height / 2
                        cardScroll.wrappedValue.scrollTo(y: max(0, target))
                    }
            } else { next }
        } footer: {
            Text("Next saves a draft on this iPhone. Choose when to create it and whether to make it current.")
                .font(.footnote).foregroundStyle(.themeInk).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func reviewFiveDay() {
        guard let fiveDay, inputs.name.input.validName else { return }
        shortcut = ShortcutReview(template: fiveDay, lineup: lineup, name: inputs.name.input.trimmed,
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
            inputs.name.suggest(original ?? title)
            inputs.choice = source
            if source == .builtIn { reviewFiveDay() }
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(title)
                    Text(detail).font(.footnote).foregroundStyle(.themeDim)
                }
                Spacer()
                if inputs.choice == source { Image(systemName: "checkmark") }
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.accessibilityLabel(title).accessibilityValue(detail)
            .accessibilityAddTraits(inputs.choice == source ? .isSelected : [])
    }
}

// Keep the disabled action legible at both appearances and all text sizes.
struct CreationButtonStyle: ButtonStyle {
    @Environment(\.workoutTheme) private var theme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(enabled ? theme.onInk : theme.ink)
            .background(enabled ? (configuration.isPressed ? theme.inkPressed : theme.ink) : theme.base,
                        in: .rect(cornerRadius: 12))
            .contentShape(Rectangle())
    }
}

private struct DraftField: ViewModifier {
    @Environment(\.workoutTheme) private var theme
    let onCard: Bool

    func body(content: Content) -> some View {
        if onCard {
            content
                .textFieldStyle(.plain)
                .padding(.horizontal, 10)
                .frame(minHeight: 45)
                .background(theme.base, in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.line))
        } else { content }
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
        ThemedForm {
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
                Button("Edit program", systemImage: "pencil") { model.editor = .editProgram(id, lineup) }
                    .accessibilityIdentifier("program.edit.draft")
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
                }.buttonStyle(WorkoutButtonStyle(variant: .primary))
                Button("Leave draft") { model.save(draft: .leave) }
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                    .accessibilityHint("Continue later from New program")
                Button("Discard draft", role: .destructive) { discard = true }
                    .buttonStyle(WorkoutButtonStyle(variant: .danger))
            }
            if !program.progress.days.isEmpty {
                ThemedSection("Edit days") {
                    ForEach(program.progress.days, id: \.id) { day in
                        Button {
                            selected = selected == day.id ? nil : day.id
                        } label: {
                            VStack(alignment: .leading) {
                                Text(day["name"].text ?? "Day")
                                if type == .mobility {
                                    let count = program.progress.exercises.filter { $0["dayId"].key == day.id }.count
                                    Text("Mobility · \(count) exercises").font(.subheadline).foregroundStyle(.themeDim)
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

struct DraftResumeButtons: View {
    @Environment(TrainingModel.self) private var model
    let lineup: ProgramLineup

    var body: some View {
        if model.canEditPrograms, !lineup.drafts.isEmpty {
            let labels = ProgramCreation.titles(lineup.drafts)
            ThemedSection("Not created yet") {
                ForEach(lineup.drafts, id: \.id) { draft in
                    Button {
                        model.save(draft: .resume(draft.id, lineup))
                    } label: {
                        Text("Continue \(labels[draft.id] ?? "draft")")
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityValue("\(draft["type"].text ?? "strength"), \(draft["weeks"].formatted) weeks")
                }
            }
        }
    }
}
