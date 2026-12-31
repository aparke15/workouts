import SwiftUI
import WorkoutDomain
import WorkoutStore

private struct ProgramReview<Value: Sendable, Content: View>: View {
    @Environment(TrainingModel.self) private var model
    let read: @Sendable (borrowing StoreCommand) throws -> Value
    @ViewBuilder let content: (Value) -> Content
    @State private var review: Value?
    @State private var failed = false

    var body: some View {
        if let review {
            content(review)
        } else if failed {
            Text("Couldn’t load this review. Refresh Programs and choose again.")
            Button("Refresh programs") {
                Task { await model.refreshPrograms() }
            }
        } else {
            ProgressView("Loading program").task {
                do {
                    let value = try await model.readProgramReview(read)
                    if !Task.isCancelled { review = value }
                } catch {
                    if !Task.isCancelled { failed = true }
                }
            }
        }
    }
}

private func weightUnit(_ exercise: RecordValue, sides: RecordValue) -> String {
    (exercise["progression"]["unit"].text ?? "") + (sides["weight"] == true ? " per side" : "")
}

struct ProgramResultsView: View {
    @Environment(TrainingModel.self) private var model
    let entry: ProgramEntry
    let lineup: ProgramLineup
    let back, start: () -> Void

    var body: some View {
        Button("Back to program", action: back)
        if entry.status == .ended, model.canEditPrograms { Button("Start next program", action: start) }
        ProgramReview(read: { [entry, lineup] in try $0.programResults(entry.id, reviewing: lineup) }) { report in
            ThemedSection("Program results") {
                if let ended = entry.endedAt {
                    Text("Ended \(Date(timeIntervalSince1970: ended / 1000), style: .date)")
                } else if entry.status == .active {
                    Text("Week \(report.currentWeek) of \(report.weeks)")
                }
                Text("\(report.total.done) of \(report.planned) sets done").font(.headline)
                if let percent = report.total.percent { Text("\(percent)% at or above goal") }
                breakdown(report.total)
            }
            ForEach(report.days) { day in
                ThemedSection(day.day["name"].text ?? "Day") {
                    ForEach(day.rows) { row in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(row.exercise["name"].text ?? "Exercise").font(.headline)
                            if row.exercise.has("replacedById") { Text("Replaced").foregroundStyle(.themeDim) }
                            if let first = row.first, let last = row.last {
                                let unit = weightUnit(row.exercise, sides: Equipment.perSide(of: row.exercise))
                                Text("Week \(first.week) top set · \(first.weight.formatted()) \(unit)")
                                if last.week != first.week {
                                    let delta = last.weight - first.weight
                                    Text("Week \(last.week) top set · \(last.weight.formatted()) \(unit)")
                                    Text("Change · \(delta > 0 ? "+" : "")\(delta.formatted()) \(unit)").bold()
                                }
                            }
                            if row.counts.done + row.counts.skipped == 0 { Text("Not logged yet") }
                            breakdown(row.counts)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    @ViewBuilder private func breakdown(_ counts: ProgramResults.Counts) -> some View {
        if counts.done + counts.skipped > 0 {
            Text("\(counts.above) above · \(counts.at) at goal · \(counts.below) below · \(counts.skipped) skipped")
        }
        if counts.warmup + counts.drop > 0 {
            Text("Excluded from goals · \(counts.warmup) warm-up · \(counts.drop) drop").foregroundStyle(.themeDim)
        }
    }
}

struct NextProgramView: View {
    let finished: ProgramEntry
    let lineup: ProgramLineup
    let back: () -> Void
    @State private var selected: RecordKey?
    private var source: RecordKey { selected ?? finished.id }

    var body: some View {
        Button("Go back", action: back)
        ThemedSection("Start from") {
            choice("Repeat this program", finished.id)
            let titles = ProgramCreation.titles(lineup.templates)
            ForEach(lineup.templates.sorted {
                ($0["name"].text ?? "").localizedStandardCompare($1["name"].text ?? "") == .orderedAscending
            }, id: \.id) { row in
                choice("\(titles[row.id] ?? "Template") · Template · \(row["weeks"].formatted) weeks", row.id)
            }
        }
        ProgramReview(read: { [finished, source, lineup] in
            try $0.nextProgramReview(after: finished.id, from: source, reviewing: lineup)
        }) { review in
            StartingWeights(review: review, name: "\(finished.name) (next)")
        }.id(source)
    }

    private func choice(_ label: String, _ id: RecordKey) -> some View {
        Button { selected = id } label: {
            HStack {
                Text(label)
                if source == id { Spacer(); Image(systemName: "checkmark").accessibilityHidden(true) }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }.accessibilityAddTraits(source == id ? .isSelected : [])
    }
}

private struct StartingWeights: View {
    @Environment(TrainingModel.self) private var model
    let review: NextProgramReview
    @State var name: String
    @State private var inputs = [RecordKey: String]()

    private func value(_ item: RecordValue) -> String {
        inputs[item["exercise"].id] ?? NextProgramReview.initialWeight(item).map { RecordValue.numeric($0).entryText } ?? ""
    }

    private var edits: [RecordKey: StartWeightEdit]? {
        var changes = [RecordKey: StartWeightEdit]()
        for item in review.items {
            let id = item["exercise"].id
            let text = value(item)
            if text.trimmed.isEmpty {
                if inputs[id] != nil { changes[id] = .clear }
            } else {
                guard let weight = text.weight else { return nil }
                if inputs[id] != nil { changes[id] = .set(weight) }
            }
        }
        return changes
    }

    var body: some View {
        ThemedSection("Next program") {
            TextField("Program name", text: $name).submitLabel(.done).editsOnTap()
            if name.trimmed.utf16.count > Limits.name { Text("Use at most \(Limits.name) characters.") }
            Text("This creates a draft with fresh goals. Previous goal overrides and logs stay in the original program.")
        }
        ThemedSection("Starting weights") {
            if review.items.isEmpty {
                Text("No weighted exercises in this program.")
            } else {
                Text("Suggestions use the last week you logged each lift. Edit a weight or clear it to start without one.")
            }
        }
        let groups = Dictionary(grouping: review.items, by: { $0["exercise"]["dayId"] })
        ForEach(review.days, id: \.id) { day in
            if let items = groups[day["id"]] {
                let title = day["name"].text ?? "Day"
                ThemedSection(title) {
                    ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                        field(item, day: title, position: index + 1)
                    }
                }
            }
        }
        Button("Next: edit program") {
            if let edits, let title = ProgramCopyName(name) {
                model.save(draft: .next(review, name: title.trimmed, edits: edits))
            }
        }.disabled(ProgramCopyName(name) == nil || name.trimmed.utf16.count > Limits.name || edits == nil)
    }

    private func field(_ item: RecordValue, day: String, position: Int) -> some View {
        let exercise = item["exercise"], rec = item["rec"]
        let name = exercise["name"].text ?? "Lift"
        let sides = Equipment.perSide(of: exercise)
        let unit = weightUnit(exercise, sides: sides)
        let weightPerSide = sides["weight"] == true, repsPerSide = sides["amount"] == true
        let reason = item["excluded"].text
        let input = Binding(get: { value(item) }, set: { inputs[exercise.id] = $0 })
        return VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.headline)
            if repsPerSide { Text("Reps per side") }
            if reason == "weight" || reason == "both" {
                Text(weightPerSide ? "Excluded sets logged with total weight." : "Excluded sets logged with weight per side.")
            }
            if reason == "amount" || reason == "both" {
                Text(repsPerSide ? "Excluded sets logged with total reps." : "Excluded sets logged with reps per side.")
            }
            if rec["kind"] == "none" {
                if reason == nil { Text("No history") }
                if exercise.has("startWeight") {
                    Text("Original weight \(exercise["startWeight"].formatted) \(unit)")
                } else if reason != nil { Text("No original weight. Enter a weight or leave blank.") }
            } else {
                Text(rec["reason"].text ?? "")
                if let last = rec["lastWeek"].text { Text(last).foregroundStyle(.themeDim) }
                if item["converted"] == true { Text("History converted to \(unit)") }
            }
            HStack {
                TextField("Start weight", text: input).keyboardType(.decimalPad).textFieldStyle(.roundedBorder).workoutSystemSurface()
                    .accessibilityLabel("\(day), lift \(position), \(name) start weight, \(unit)\(repsPerSide ? ", reps per side" : "")")
                    .accessibilityIdentifier("next.weight.\(day).\(position)")
                Text(unit)
            }
            if !input.wrappedValue.trimmed.isEmpty && input.wrappedValue.weight == nil {
                Text("Enter a weight from 0 to \(Limits.value) or clear the field.")
            }
        }.editsOnTap()
    }
}
