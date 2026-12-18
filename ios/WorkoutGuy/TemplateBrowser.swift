import SwiftUI
import WorkoutDomain
import WorkoutStore

struct TemplateBrowserButton: View {
    let lineup: ProgramLineup
    let oneOff: Bool
    var initialName = ""
    @Environment(TrainingModel.self) private var model
    private struct Review: Identifiable {
        let id = UUID()
        let lineup: ProgramLineup
        let unit: String
    }
    @State private var browsing: Review?

    var body: some View {
        Button(oneOff ? "Pick a workout template" : "Browse built-in programs", systemImage: "list.bullet.rectangle") {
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
    @State var name: String
    @State private var dayCount: Int?
    @State private var level: String?
    @State private var gear: BuiltinTemplate.Gear?
    @State private var short = false
    @State private var chosen: BuiltinTemplate?
    @State private var inspecting: BuiltinTemplate?
    @State private var weights = false

    private var catalog: [BuiltinTemplate] { oneOff ? BuiltinTemplate.workouts : BuiltinTemplate.programs }
    private var matches: [BuiltinTemplate] {
        catalog.filter { $0.matches(dayCount: dayCount, level: level, gear: gear, short: short) }
    }
    private var visible: BuiltinTemplate? { matches.first { $0.id == chosen?.id } }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                List {
                    filters.id("filters")
                    if !oneOff, chosen != nil { selection }
                    if matches.isEmpty {
                        Text("No templates match").accessibilityIdentifier("templates.empty")
                    }
                    ForEach(ProgramType.allCases, id: \.self) { type in
                        let items = matches.filter { $0.type == type }
                        if !items.isEmpty {
                            Section(type.rawValue.capitalized) {
                                ForEach(items) { template in
                                    row(template) { pick(template, scroll: scroll) }
                                }
                            }
                        }
                    }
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
                            pick(item, scroll: scroll)
                        }
                    }
                }
                .navigationDestination(isPresented: $weights) {
                    if let visible {
                        TemplateWeights(template: visible, lineup: lineup, unit: unit, name: name) {
                            create(visible, weights: $0)
                        }
                    }
                }
            }
        }
    }

    private var filters: some View {
        Section(oneOff ? "Filter workouts" : "Filter templates") {
            if oneOff {
                Toggle("30 minutes or less", isOn: $short).accessibilityIdentifier("templates.short")
            } else {
                Picker("Days a week", selection: $dayCount) {
                    Text("Any").tag(Int?.none)
                    ForEach(Set(catalog.map { $0.days.count }).sorted(), id: \.self) { n in
                        Text("\(n) days").tag(Optional(n))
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

    private func pick(_ item: BuiltinTemplate, scroll: ScrollViewProxy) {
        if name.trimmed.isEmpty || name == chosen?.name { name = item.name }
        chosen = item
        scroll.scrollTo("filters", anchor: .top)
    }

    private func create(_ template: BuiltinTemplate, weights: [RecordKey: Double]) {
        guard visible?.id == template.id, name.validName else { return }
        dismiss()
        model.save(draft: .begin(name.trimmed, .catalog(template.id, weights: weights), lineup))
    }

    private var selection: some View {
        Section("Selected program") {
            if let visible {
                Text(visible.name).font(.headline)
            } else {
                Text("The selected program is hidden. Clear filters or choose another program.")
            }
            TextField("Program name", text: $name).accessibilityIdentifier("templates.name")
            let weighted = visible?.lifts.isEmpty == false
            Button(weighted ? "Next: start weights" : "Next: edit program") {
                if weighted { weights = true }
                else if let visible { create(visible, weights: [:]) }
            }.disabled(visible == nil || !name.validName).accessibilityIdentifier("templates.next")
        }
    }

    private func row(_ item: BuiltinTemplate, pick: @escaping () -> Void) -> some View {
        HStack {
            Button {
                if oneOff { inspecting = item } else { pick() }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.name).font(.headline)
                    Text([item.level, item.weeks.map { "\($0) weeks" }, item.duration].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary)
                    Text(item.summary).font(.body)
                    if chosen?.id == item.id { Label("Selected", systemImage: "checkmark") }
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("templates.pick." + item.id)
            .accessibilityAddTraits(chosen?.id == item.id ? .isSelected : [])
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
        List {
            Section {
                Text(template.name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text(template.summary)
                if let about = template.about { Text(about) }
                let gear = template.equipment.filter { $0 != "bodyweight" }
                Text(gear.isEmpty ? "No equipment needed" : "You need: " + gear.joined(separator: ", "))
            }
            ForEach(Array(template.days.enumerated()), id: \.offset) { _, day in
                Section(template.weeks == nil ? "Exercises" : day.name) {
                    if template.weeks != nil, let notes = day.notes { Text(notes) }
                    ForEach(Array(day.groups.enumerated()), id: \.offset) { _, group in
                        VStack(alignment: .leading, spacing: 8) {
                            if group.count > 1 { Text("Superset").font(.caption.bold()) }
                            ForEach(Array(group.enumerated()), id: \.offset) { _, move in
                                VStack(alignment: .leading) {
                                    Text(move["name"].text ?? "").bold()
                                    Text(details(move)).foregroundStyle(.secondary)
                                    if let note = move["notes"].text { Text(note) }
                                }.accessibilityElement(children: .combine)
                            }
                        }
                    }
                }
            }
            Text("Stop if something hurts, and check with a professional if you’re unsure.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .safeAreaInset(edge: .bottom) {
            Button(template.weeks == nil ? "Start workout" : "Use this template", action: choose)
                .buttonStyle(.borderedProminent).controlSize(.large)
                .accessibilityIdentifier("templates.use")
                .frame(maxWidth: .infinity).padding().background(.bar)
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
