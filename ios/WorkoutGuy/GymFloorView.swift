import SwiftUI
import WorkoutDomain
import WorkoutStore

private func amount(_ n: Double) -> String { RecordValue.numeric(n).entryText }

private func sideText(_ plates: [Double]) -> String {
    // A valid imported inventory can contain hundredths. Keep a very
    // large stack readable without laying out thousands of views.
    if plates.count > 16 {
        return Set(plates).sorted(by: >).map { size in
            "\(plates.filter { $0 == size }.count) × \(amount(size))"
        }.joined(separator: " · ")
    }
    return plates.map(amount).joined(separator: " · ")
}

private func loadText(_ plates: [Double], bar: Double) -> String {
    if plates.isEmpty { return bar > 0 ? "Just the bar" : "Nothing" }
    return (bar > 0 ? "Bar + " : "") + sideText(plates) + " / side"
}

private struct Chip: View {
    let value: Double
    let label: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if selected { Image(systemName: "checkmark") }
                Text(amount(value))
            }.frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(WorkoutButtonStyle(variant: selected ? .primary : .secondary, size: .small, expand: false))
        .accessibilityLabel("\(amount(value)) \(label)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct PlatesEditor: View {
    @Environment(TrainingModel.self) private var model
    @State private var source: PlateSettings
    @State private var unit: String
    @State private var bars = [String: String]()
    @State private var sizes = [String: [Double]]()

    init(source: PlateSettings, unit: String?) {
        _source = State(initialValue: source)
        _unit = State(initialValue: unit ?? source.unit)
    }

    private func bar(_ u: String) -> String { bars[u] ?? amount(source.plates(u).bar) }

    private var edits: [String: PlateSet]? {
        var changed = [String: PlateSet]()
        for u in ["lb", "kg"] {
            let old = source.plates(u)
            guard let weight = bar(u).weight, weight <= 1000 else { return nil }
            let value = PlateSet(bar: weight, plates: sizes[u] ?? old.plates)
            if value != old { changed[u] = value }
        }
        return changed
    }

    var body: some View {
        let stored = source.plates(unit)
        let selected = sizes[unit] ?? stored.plates
        let choices = Set(PlateSet.choices(unit) + stored.plates).sorted(by: >)
        let columns = [GridItem(.adaptive(minimum: 86))]
        Picker("Plates for", selection: $unit) {
            Text("lb").tag("lb")
            Text("kg").tag("kg")
        }.pickerStyle(.segmented)
        ThemedSection("Barbell (\(unit))") {
            LazyVGrid(columns: columns) {
                ForEach(PlateSet.commonBars(unit), id: \.self) { weight in
                    Chip(value: weight, label: "\(unit) bar", selected: bar(unit).weight == weight) {
                        bars[unit] = amount(weight)
                    }
                }
            }
            let u = unit
            LabeledContent("Barbell weight (\(u))") {
                TextField("Weight", text: Binding(get: { bar(u) }, set: { bars[u] = $0 }))
                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("plates.bar.\(u)")
            }.editsOnTap().id(u)
            ForEach(["lb", "kg"], id: \.self) { key in
                if (bar(key).weight ?? .infinity) > 1000 {
                    Text("Enter a bar weight from 0 to 1000 \(key).").foregroundStyle(.themeBad)
                }
            }
        }
        ThemedSection("Plates you have (\(unit))") {
            LazyVGrid(columns: columns) {
                ForEach(choices, id: \.self) { size in
                    let on = selected.contains(size)
                    Chip(value: size, label: "\(unit) plates", selected: on) {
                        sizes[unit] = on ? selected.filter { $0 != size } : (selected + [size]).sorted(by: >)
                    }
                    .disabled(on ? selected.count == 1 : selected.count >= 12)
                }
            }
            let ez = stored.withBar("ez", unit: unit)
            let trap = stored.withBar("trap", unit: unit)
            Text("Choose 1–12 sizes. Any number of pairs can be used. EZ bar \(amount(ez.bar)) \(unit), trap bar \(amount(trap.bar)) \(unit).")
                .font(.footnote).foregroundStyle(.themeDim)
        }
        Button("Save plates") {
            guard let edits else { return }
            let review = source
            model.save(edit: .plates) { tx, stamp in try tx.savePlates(edits, reviewing: review, stamp) }
        }.disabled(edits?.isEmpty != false)
    }
}

struct BarPicker: View {
    let name: String
    @Binding var bar: String?

    var body: some View {
        let guess = Equipment.bar(of: ["name": .string(name), "metric": "weight_reps"])
        let labels = ["barbell": "Barbell", "none": "No bar", "ez": "EZ bar", "trap": "Trap bar"]
        Picker("Bar", selection: $bar) {
            Text("Automatic · \(labels[guess]!)").tag(String?.none)
            ForEach(["barbell", "ez", "trap", "none"], id: \.self) { kind in
                Text(labels[kind]!).tag(Optional(kind))
            }
        }.accessibilityIdentifier("exercise.bar")
        if bar == nil && name.validName { Text("Guessed from the name").font(.footnote).foregroundStyle(.themeDim) }
    }
}

struct ExerciseLoadEditor: View {
    @Environment(TrainingModel.self) private var model
    let target: WorkoutTarget
    let exercise: RecordValue
    @State private var bar: String?
    @State private var unit: String
    @State private var start: String

    init(target: WorkoutTarget, exercise: RecordValue) {
        self.target = target
        self.exercise = exercise
        _bar = State(initialValue: exercise["bar"].text)
        _unit = State(initialValue: exercise.unit)
        _start = State(initialValue: exercise["startWeight"].entryText)
    }

    var body: some View {
        ThemedSection(exercise["name"].text ?? "") {
            Picker("Unit", selection: $unit) {
                Text("lb").tag("lb")
                Text("kg").tag("kg")
            }.pickerStyle(.segmented)
            BarPicker(name: exercise["name"].text ?? "", bar: $bar)
            LabeledContent("Starting weight") {
                TextField("Optional", text: $start).multilineTextAlignment(.trailing)
                    .keyboardType(.decimalPad).accessibilityIdentifier("load.start")
            }.editsOnTap()
            if unit != exercise.unit { Text("Changing units does not convert existing weights.") }
            if Equipment.perSide(of: exercise)["weight"] == true { Text("Weight per side hides plates and warm-ups.") }
            Text("Updates this exercise and regenerates open goals. Clears last-set undo.")
                .font(.footnote).foregroundStyle(.themeDim)
        }
        Button("Save load") {
            let ex = exercise, review = target, selected = unit, kind = bar, weight = start.weight
            model.save { tx, stamp in
                try tx.editLoad(review, exercise: ex, unit: selected, bar: kind, startWeight: weight, stamp)
            }
        }.disabled((!start.trimmed.isEmpty && start.weight == nil) ||
                   (bar == exercise["bar"].text && unit == exercise.unit && start.weight == exercise["startWeight"].number))
    }
}

struct PlateLine: View {
    @Environment(TrainingModel.self) private var model
    let set: PlateSet
    let unit: String
    let weight: Double
    @Binding var draft: String
    @State private var showing = false
    @State private var settings = false

    var body: some View {
        switch set.load(for: weight) {
        case .underBar(let bar):
            Text("Less than the bar (\(amount(bar)))").foregroundStyle(.themeDim)
        case .exact(let side):
            detail(loadText(side, bar: set.bar))
        case .nearest(let below, let above):
            let nearest = [below, above].compactMap { $0 }.map { amount($0.total) }.joined(separator: " or ")
            detail("Can’t load \(amount(weight)) · nearest \(nearest)")
        }
    }

    private func detail(_ text: String) -> some View {
        Button {
            showing = true
        } label: {
            HStack {
                Text(text)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Plates: \(text)")
        .accessibilityHint("Show plates per side and available loads")
        .sheet(isPresented: $showing, onDismiss: {
            if settings { settings = false; model.editor = .plates(unit) }
        }) {
            PlateDetail(set: set, unit: unit, weight: weight, draft: $draft, settings: $settings)
        }
    }
}

private struct PlateDetail: View {
    @Environment(\.dismiss) private var dismiss
    let set: PlateSet
    let unit: String
    let weight: Double
    @Binding var draft: String
    @Binding var settings: Bool
    @State private var preview: Double?

    var body: some View {
        let bar = preview ?? set.bar
        let options = [set.bar] + (PlateSet.commonBars(unit) + [0]).filter { $0 != set.bar }
        NavigationStack {
            ThemedList {
                ThemedSection("Preview a different bar") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 86))]) {
                        ForEach(options, id: \.self) { n in
                            Chip(value: n, label: "\(unit) bar", selected: bar == n) { preview = n }
                        }
                    }
                    Text("Only for this preview. Your saved bar stays the same.").font(.footnote)
                }
                switch PlateSet(bar: bar, plates: set.plates).load(for: weight) {
                case .underBar:
                    Text("Less than the bar (\(amount(bar)) \(unit))")
                case .exact(let side):
                    ThemedSection("Plates per side") {
                        if !side.isEmpty, side.count <= 16, let largest = side.first {
                            ScrollView(.horizontal) {
                                HStack(spacing: 2) {
                                    ForEach(side.indices, id: \.self) { index in
                                        Text(amount(side[index])).font(.caption.bold()).padding(5)
                                            .frame(minHeight: 40 + 60 * side[index] / largest)
                                            .background(.themeInk, in: RoundedRectangle(cornerRadius: 5))
                                            .foregroundStyle(.themeOnInk)
                                    }
                                }
                            }.accessibilityHidden(true)
                        }
                        Text(loadText(side, bar: bar)).font(.headline)
                        let total = (side.reduce(0, +) * 200).rounded() / 100
                        Text("\(amount(bar)) bar + \(amount(total)) in plates = \(amount(weight)) \(unit)")
                    }
                case .nearest(let below, let above):
                    ThemedSection("Nearest loads") {
                        ForEach([below, above].compactMap { $0 }, id: \.total) { load in
                            Button("\(amount(load.total)) \(unit) · \(loadText(load.perSide, bar: bar))") {
                                draft = amount(load.total)
                                dismiss()
                            }.frame(minHeight: 44)
                        }
                    }
                }
                Button("Change plates in settings") { settings = true; dismiss() }
            }
            .navigationTitle("\(amount(weight)) \(unit)")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

struct WarmupRow: View {
    @Environment(TrainingModel.self) private var model
    let exercise: RecordValue
    let steps: [WarmupStep]
    let ticks: Set<Int>
    let target: WorkoutTarget
    @State private var expanded = false

    var body: some View {
        let count = steps.indices.filter(ticks.contains).count
        let summary = "Warm-up · \(steps.count) \(steps.count == 1 ? "set" : "sets")"
            + (count == 0 ? "" : " · \(count) done")
        DisclosureGroup(summary, isExpanded: $expanded) {
            ForEach(steps.indices, id: \.self) { index in
                let step = steps[index], side = step.load.perSide
                let weight = amount(step.load.total)
                let label = (side.isEmpty && index == 0 ? "Bar" : weight) + " × \(step.reps)"
                let detail = side.isEmpty ? "\(weight) \(exercise.unit)" : sideText(side) + " / side"
                let checked = ticks.contains(index)
                Button {
                    let review = target, id = exercise.id, ramp = steps
                    model.save { tx, _ in try tx.toggleWarmup(index, exercise: id, steps: ramp, target: review) }
                } label: {
                    HStack {
                        Image(systemName: checked ? "checkmark.square.fill" : "square")
                        Text(label).bold()
                        Spacer()
                        Text(detail).font(.subheadline)
                    }.frame(minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("\(label) · \(detail)")
                .accessibilityAddTraits(checked ? .isSelected : [])
            }
            Text("Checklist only. These sets are never logged.").font(.footnote)
        }.frame(minHeight: 44)
    }
}
