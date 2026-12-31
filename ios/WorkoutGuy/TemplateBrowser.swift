import SwiftUI
import WorkoutDomain
import WorkoutStore

/// A suggested title follows the pick until the user supplies their own.
struct TemplateName {
    private var value = ""
    private var edited = false

    var input: String {
        get { value }
        set { value = newValue; edited = !newValue.trimmed.isEmpty }
    }

    mutating func suggest(_ title: String) {
        if !edited { value = title }
    }
}

struct TemplateBrowserButton: View {
    let lineup: ProgramLineup
    let oneOff: Bool
    var initialName = TemplateName()
    @Environment(TrainingModel.self) private var model
    private struct Review: Identifiable {
        let id = UUID()
        let lineup: ProgramLineup
        let unit: String
    }
    @State private var browsing: Review?

    var body: some View {
        Button(oneOff ? "Pick a workout template" : "Browse program templates", systemImage: "list.bullet.rectangle") {
            browsing = Review(lineup: lineup, unit: model.snapshot?.equipment.unit ?? "lb")
        }
        .accessibilityIdentifier(oneOff ? "templates.workouts" : "templates.programs")
        .sheet(item: $browsing) { review in
            TemplateBrowser(lineup: review.lineup, unit: review.unit, oneOff: oneOff, name: initialName)
        }
    }
}

private struct TemplateBrowser: View {
    @Environment(TrainingModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let lineup: ProgramLineup
    let unit: String
    let oneOff: Bool
    @State var name: TemplateName
    @FocusState private var editingName: Bool
    @State private var dayCount: Int?
    @State private var level: String?
    @State private var gear: BuiltinTemplate.Gear?
    @State private var short = false
    private enum Pick: Equatable {
        case builtIn(BuiltinTemplate)
        case saved(RecordKey)
    }
    @State private var chosen: Pick?
    @State private var inspecting: BuiltinTemplate?
    @State private var weights: BuiltinTemplate?

    private var catalog: [BuiltinTemplate] { oneOff ? BuiltinTemplate.workouts : BuiltinTemplate.programs }
    private var matches: [BuiltinTemplate] {
        catalog.filter { $0.matches(dayCount: dayCount, level: level, gear: gear, short: short) }
    }
    private var saved: [RecordValue] {
        guard !oneOff else { return [] }
        return lineup.templates.filter { dayCount == nil || lineup.templateDayCounts[$0.id] == dayCount }
    }
    private var dayCounts: [Int] {
        Set(catalog.map { $0.days.count }).union(lineup.templateDayCounts.values).filter { $0 > 0 }.sorted()
    }
    private var visible: Pick? {
        switch chosen {
        case .builtIn(let item) where matches.contains(where: { $0.id == item.id }): chosen
        case .saved(let id) where saved.contains(where: { $0.id == id }): chosen
        default: nil
        }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                ThemedList {
                    filters.id("filters")
                    if !oneOff, chosen != nil { selection }
                    if !saved.isEmpty { savedSection(scroll) }
                    if matches.isEmpty && saved.isEmpty {
                        Text("No templates match").accessibilityIdentifier("templates.empty")
                    }
                    ForEach(ProgramType.allCases, id: \.self) { type in
                        let items = matches.filter { $0.type == type }
                        if !items.isEmpty {
                            ThemedSection(type.rawValue.capitalized) {
                                ForEach(items) { template in
                                    row(template) { pick(.builtIn(template), title: template.name, scroll: scroll) }
                                }
                            }
                        }
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if chosen != nil { nextButton }
                }
                .navigationTitle(oneOff ? "Workout templates" : "Program templates")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }.accessibilityIdentifier("templates.cancel")
                    }
                    ToolbarItem(placement: .keyboard) { DismissKeyboard() }
                }
                .navigationDestination(item: $inspecting) { item in
                    TemplateInspection(template: item, unit: unit) {
                        if oneOff {
                            let review = lineup
                            dismiss()
                            model.save { tx, stamp in try tx.startWorkoutTemplate(item.id, reviewing: review, stamp) }
                        } else {
                            inspecting = nil
                            pick(.builtIn(item), title: item.name, scroll: scroll)
                        }
                    }
                }
                .navigationDestination(item: $weights) { template in
                    TemplateWeights(template: template, lineup: lineup, unit: unit, name: name.input.trimmed) {
                        create(.catalog(template.id, weights: $0))
                    }
                }
            }
        }
    }

    private var filters: some View {
        ThemedSection(oneOff ? "Filter workouts" : "Filter templates") {
            if oneOff {
                Toggle("30 minutes or less", isOn: $short).accessibilityIdentifier("templates.short")
            } else {
                Picker("Days a week", selection: $dayCount) {
                    Text("Any").tag(Int?.none)
                    ForEach(dayCounts, id: \.self) { n in
                        Text(dayText(n)).tag(Optional(n))
                    }
                }.accessibilityIdentifier("templates.days")
                Picker("Experience", selection: $level) {
                    Text("Any").tag(String?.none)
                    ForEach(["beginner", "intermediate", "advanced"], id: \.self) { value in
                        Text(value.capitalized).tag(Optional(value))
                    }
                }.accessibilityIdentifier("templates.level")
            }
            Picker("Equipment", selection: $gear) {
                Text("Any").tag(BuiltinTemplate.Gear?.none)
                ForEach(BuiltinTemplate.Gear.allCases, id: \.self) { value in
                    Text(value.rawValue.capitalized).tag(Optional(value))
                }
            }.accessibilityIdentifier("templates.gear")
            if gear != nil || level != nil || dayCount != nil || short {
                Button("Clear filters") { gear = nil; level = nil; dayCount = nil; short = false }
                    .accessibilityIdentifier("templates.clear")
            }
        }
    }

    private func dayText(_ count: Int) -> String {
        count == 1 ? "1 day" : "\(count) days"
    }

    private func savedSection(_ scroll: ScrollViewProxy) -> some View {
        let titles = ProgramCreation.titles(lineup.templates)
        return ThemedSection("Your templates") {
            if level != nil || gear != nil {
                Text("Experience and equipment filters only apply to built-in programs.")
                    .font(.footnote).foregroundStyle(.themeDim)
            }
            ForEach(saved, id: \.id) { row in
                let count = lineup.templateDayCounts[row.id, default: 0]
                let selected = chosen == .saved(row.id)
                Button {
                    pick(.saved(row.id), title: row["name"].text ?? "", scroll: scroll)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(titles[row.id] ?? "Template").font(.headline)
                        Text("\(row["type"].text ?? "strength") · \(dayText(count)) · \(row["weeks"].formatted) weeks")
                            .font(.subheadline).foregroundStyle(.themeDim)
                        if selected { Label("Selected", systemImage: "checkmark") }
                    }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("templates.saved." + row.id.units.map { String($0, radix: 16) }.joined(separator: "-"))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private func pick(_ item: Pick, title: String, scroll: ScrollViewProxy) {
        editingName = false
        name.suggest(title)
        chosen = item
        scroll.scrollTo("filters", anchor: .top)
    }

    private func create(_ source: DraftSource) {
        guard visible != nil, name.input.validName else { return }
        dismiss()
        model.save(draft: .begin(name.input.trimmed, source, lineup))
    }

    private var selection: some View {
        ThemedSection("Selected program") {
            switch visible {
            case .builtIn(let item): Text(item.name).font(.headline)
            case .saved(let id): Text(ProgramCreation.titles(lineup.templates)[id] ?? "Template").font(.headline)
            case nil: Text("The selected program is hidden. Clear filters or choose another program.")
            }
            TextField("Program name", text: $name.input).focused($editingName)
                .submitLabel(.done).accessibilityIdentifier("templates.name").editsOnTap()
        }
    }

    // Keep the action above the keyboard and its full-width accessory hit area.
    private var nextButton: some View {
        let weighted = if case .builtIn(let item) = visible { !item.lifts.isEmpty } else { false }
        return Button(weighted ? "Next: start weights" : "Next: edit program") {
            editingName = false
            switch visible {
            case .builtIn(let item):
                if weighted { weights = item }
                else { create(.catalog(item.id, weights: [:])) }
            case .saved(let id): create(.template(id))
            case nil: break
            }
        }
        .disabled(visible == nil || !name.input.validName)
        .buttonStyle(WorkoutButtonStyle(variant: .primary))
        .accessibilityIdentifier("templates.next")
        .frame(maxWidth: .infinity).padding().background(.themeBase)
    }

    private func row(_ item: BuiltinTemplate, pick: @escaping () -> Void) -> some View {
        HStack {
            Button {
                if oneOff { inspecting = item } else { pick() }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.name).font(.headline)
                    Text([item.level, item.weeks.map { "\($0) weeks" }, item.duration].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.themeDim)
                    Text(item.summary).font(.body)
                    if chosen == .builtIn(item) { Label("Selected", systemImage: "checkmark") }
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("templates.pick." + item.id)
            .accessibilityAddTraits(chosen == .builtIn(item) ? .isSelected : [])
            if !oneOff {
                Button { inspecting = item } label: {
                    Image(systemName: "info.circle").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("What’s in \(item.name)")
                .accessibilityIdentifier("templates.inspect." + item.id)
            }
        }
    }
}

private struct TemplateInspection: View {
    let template: BuiltinTemplate
    let unit: String
    let choose: () -> Void

    var body: some View {
        ThemedList {
            Section {
                Text(template.name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text(template.summary)
                if let about = template.about { Text(about) }
                let gear = template.equipment.filter { $0 != "bodyweight" }
                Text(gear.isEmpty ? "No equipment needed" : "You need: " + gear.joined(separator: ", "))
            }
            ForEach(Array(template.days.enumerated()), id: \.offset) { _, day in
                ThemedSection(template.weeks == nil ? "Exercises" : day.name) {
                    if template.weeks != nil, let notes = day.notes { Text(notes) }
                    ForEach(Array(day.groups.enumerated()), id: \.offset) { _, group in
                        VStack(alignment: .leading, spacing: 8) {
                            if group.count > 1 { Text("Superset").font(.caption.bold()) }
                            ForEach(Array(group.enumerated()), id: \.offset) { _, move in
                                VStack(alignment: .leading) {
                                    Text(move["name"].text ?? "").bold()
                                    Text(details(move)).foregroundStyle(.themeDim)
                                    if let note = move["notes"].text { Text(note) }
                                }.accessibilityElement(children: .combine)
                            }
                        }
                    }
                }
            }
            Text("Stop if something hurts, and check with a professional if you’re unsure.")
                .font(.footnote).foregroundStyle(.themeDim)
        }
        .safeAreaInset(edge: .bottom) {
            Button(template.weeks == nil ? "Start workout" : "Use this template", action: choose)
                .buttonStyle(WorkoutButtonStyle(variant: .primary))
                .accessibilityIdentifier("templates.use")
                .frame(maxWidth: .infinity).padding().background(.themeBase)
        }
    }

    private func details(_ move: RecordValue) -> String {
        let timer = move["timer"]
        if let blocks = timer["blocks"].elements {
            var parts = blocks.map { block -> String in
                let single: RecordValue = ["blocks": .array([block]), "repeat": 1, "restBetween": 0]
                return IntervalTimer(single)?.describe(single) ?? ""
            }
            if let count = timer["repeat"].int, count > 1 { parts.append("\(count) times through") }
            return parts.joined(separator: " · ")
        }
        let side = Equipment.perSide(of: move)["amount"] == true ? " per side" : ""
        var parts = ["\(move["defaultSets"].formatted) × \(move["repRange"].text ?? "")\(side)"]
        let p = BuiltinTemplate.progression(move, unit: unit)
        if template.weeks != nil, p["type"] != "none" {
            let kind = p["type"] == "double_progression" ? "double progression" : "fixed increment"
            parts.append("\(kind), +\(p["increment"].entryText) \(unit)")
        }
        if let rest = move["restSeconds"].int, rest > 0 { parts.append("rest " + IntervalTimer.clock(rest)) }
        return parts.joined(separator: " · ")
    }
}
