import SwiftUI
import WorkoutDomain
import WorkoutStore

struct TemplateWeights: View {
    @Environment(TrainingModel.self) private var model
    let template: BuiltinTemplate
    let lineup: ProgramLineup
    let unit, name: String
    let create: ([RecordKey: Double]) -> Void
    @State private var suggestions: [RecordKey: RecordValue]?
    @State private var inputs = [RecordKey: String]()
    @State private var failed = false
    @FocusState private var editing: RecordKey?

    private func text(_ key: RecordKey) -> String {
        if let edit = inputs[key] { return edit }
        guard let item = suggestions?[key], item["kind"] == "bump" || item["kind"] == "repeat" else { return "" }
        return item["weight"].entryText
    }

    private var weights: [RecordKey: Double]? {
        var result = [RecordKey: Double]()
        for lift in template.lifts {
            let value = text(lift.id)
            if value.trimmed.isEmpty { continue }
            guard let amount = value.weight else { return nil }
            if amount > 0 { result[lift.id] = amount }
        }
        return result
    }

    private var lifts: some View {
        ThemedList {
            ThemedSection(name) {
                Text("Set a weight for each lift or leave it blank. Suggestions use compatible history in \(unit). Clear a suggestion for no weight goal.")
            }
            if let suggestions {
                ForEach(template.lifts) { lift in
                    field(lift, rec: suggestions[lift.id])
                }
            } else if failed {
                Text("Couldn’t load starting weights. Return to Programs and choose again.")
            } else {
                ProgressView("Checking history").task {
                    let item = template, review = lineup
                    do {
                        suggestions = try await model.readProgramReview {
                            try $0.templateRecommendations(for: item, reviewing: review)
                        }
                    } catch { if !Task.isCancelled { failed = true } }
                }
            }
        }
    }

    var body: some View {
        // Keep the actions outside the scrolling list. The floating keyboard
        // toolbar can cover both actions, so put Done in the navigation bar.
        VStack(spacing: 0) {
            lifts
            if suggestions != nil {
                VStack {
                    Button("Next: edit program") { if let weights { create(weights) } }
                        .buttonStyle(WorkoutButtonStyle(variant: .primary))
                        .disabled(weights == nil).accessibilityIdentifier("templates.create")
                    Button { create([:]) } label: {
                        Text("Skip, leave them all blank")
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("templates.blank")
                }.frame(maxWidth: .infinity).padding(.top, 8).background(.themeBase)
            }
        }
        .navigationTitle("Start weights")
        .toolbar {
            if editing != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { editing = nil }
                }
            }
        }
    }

    private func field(_ lift: BuiltinTemplate.Lift, rec: RecordValue?) -> some View {
        let move = lift.move
        let title = move["name"].text ?? ""
        let sides = Equipment.perSide(of: move)
        let units = unit + (sides["weight"] == true ? " per side" : "")
        let range = (move["repRange"].text ?? "") + " reps" + (sides["amount"] == true ? " per side" : "")
        return VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(([range] + lift.days).joined(separator: " · ")).font(.subheadline)
            if let rec, rec["kind"] == "back_off" {
                Text("Last time, \(rec["lastWeek"].text ?? ""). Too heavy for \(range).")
            } else {
                Text(rec?["kind"] == "none" ? "No history" : rec?["reason"].text ?? "No history").foregroundStyle(.themeDim)
            }
            HStack {
                TextField("Blank", text: Binding(get: { text(lift.id) }, set: { inputs[lift.id] = $0 }))
                    .keyboardType(.decimalPad).textFieldStyle(.roundedBorder).workoutSystemSurface()
                    .focused($editing, equals: lift.id)
                    .frame(minHeight: 44)
                    .accessibilityLabel("\(title) start weight in \(units)")
                    .accessibilityIdentifier("templates.weight." + (lift.id.string ?? title))
                Text(units)
            }
            if !text(lift.id).trimmed.isEmpty && text(lift.id).weight == nil {
                Text("Enter a weight from 0 to \(Limits.value) or leave it blank.")
            }
        }.editsOnTap()
    }
}
