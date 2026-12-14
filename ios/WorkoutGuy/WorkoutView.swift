import SwiftUI
import WorkoutDomain
import WorkoutStore

extension TrainingDay {
    func title(_ exercise: RecordValue) -> String {
        [labels[exercise.id], exercise["name"].text].compactMap { $0 }.joined(separator: " · ")
    }
}

extension RecordValue {
    var unit: String { self["progression"]["unit"].text ?? "" }
    var formatted: String { number?.formatted(.number.precision(.fractionLength(0...4))) ?? "–" }
    func summary(unit: String) -> String {
        let goal = Goals.effective(self)
        let manual = Goals.overridden(self) ? " · Manual" : ""
        return "Set \(self["setNumber"].formatted) · \(goal["weight"].formatted) \(unit) × \(goal["reps"].formatted)\(manual)"
    }
}

struct WorkoutView: View {
    @Environment(TrainingModel.self) private var model
    let program: TrainingProgram
    let day: TrainingDay
    let session: WorkoutSession

    var body: some View {
        @Bindable var model = model
        List {
            Section {
                Text("\(day.logs.count) of \(day.plans.count) sets logged")
                    .font(.headline)
                ProgressView(value: Double(day.logs.count), total: Double(day.plans.count))
                WorkoutTiming(session: session)
                if let sequence = session.undoSequence {
                    Button("Undo last set", systemImage: "arrow.uturn.backward") {
                        model.save { tx, stamp in try tx.undoLastSet(sequence: sequence, stamp) }
                    }
                }
            } header: {
                let name = program.progress.days.first { $0.id == RecordKey(session.dayId) }?["name"].text ?? ""
                Text("\(name) · Week \(session.week)").textCase(nil)
            }
            if let plan = day.next, let exercise = day.exercises.first(where: { $0["id"] == plan["exerciseId"] }) {
                SetEntry(title: day.title(exercise), plan: plan, exercise: exercise).id(plan.id)
                    .disabled(session.pausedAt != nil)
                if let rest = session.rest { RestControls(rest: rest) }
            } else {
                Button("Finish workout") { model.save { tx, stamp in try tx.finishWorkout(stamp) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.blockingRepeatTap)
            }
            Section("Workout order") {
                ForEach(day.plans, id: \.id) { plan in
                    if let ex = day.exercises.first(where: { $0["id"] == plan["exerciseId"] }) {
                        VStack(alignment: .leading) {
                            Text("\(day.title(ex)) · Set \(plan["setNumber"].formatted)")
                            if let log = day.logs[plan.id] {
                                if log["done"] == false {
                                    Label("Skipped", systemImage: "forward.end")
                                } else {
                                    Label("\(log["actualWeight"].formatted) \(ex.unit) × \(log["actualReps"].formatted) logged",
                                          systemImage: "checkmark.circle.fill")
                                }
                            } else {
                                Text(plan.id == day.next?.id ? "Up next" : "Open").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            ForEach(program.recommendations.filter { item in day.exercises.contains(item["exercise"]) }, id: \.self) { item in
                let ex = item["exercise"], rec = item["rec"]
                Section(ex["name"].text ?? "") {
                    if let weight = rec["weight"].number {
                        Text("Suggested start · \(weight.formatted()) \(ex.unit)")
                        Text(rec["reason"].text ?? "").foregroundStyle(.secondary)
                    }
                    let next = program.progress.plans.filter {
                        $0["exerciseId"].key == ex.id && $0["week"].int == session.week + 1
                    }.sorted { ($0["setNumber"].int ?? 0) < ($1["setNumber"].int ?? 0) }
                    if !next.isEmpty {
                        Text("Week \(session.week + 1) goals").font(.headline)
                        ForEach(next, id: \.id) { Text($0.summary(unit: ex.unit)) }
                    }
                }
            }
        }
        .sheet(item: $model.correction) { request in
            NavigationStack { CorrectDurationView(request: request) }
                .interactiveDismissDisabled(model.saving)
        }
        .scrollDismissesKeyboard(.immediately)
        .toolbar { ToolbarItem(placement: .keyboard) { DismissKeyboard() } }
    }
}

private struct WorkoutTiming: View {
    @Environment(TrainingModel.self) private var model
    @Environment(\.scenePhase) private var phase
    let session: WorkoutSession

    var body: some View {
        let paused = session.pausedAt != nil
        HStack {
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                let now = session.pausedAt ?? TrainingModel.now
                let elapsed = clock(session.stopwatch.activeMs(at: now) / 1000)
                VStack(alignment: .leading) {
                    Text(paused ? "Paused at \(elapsed)" : "Active \(elapsed)")
                    if let rest = session.rest {
                        let left = (rest.remainingMs(at: now) + 999) / 1000
                        let complete = rest.isExpired || model.alerts.observed == rest
                        Text(complete || left == 0 ? "Rest complete" : "Rest \(clock(left))").bold()
                            .onChange(of: left == 0, initial: true) {
                                if !paused, left == 0 { model.alerts.tick(rest, at: now) }
                            }
                    } else {
                        Text("No rest").foregroundStyle(.secondary)
                    }
                }
                .monospacedDigit()
            }
            .id(phase)
            Spacer()
            Button(paused ? "Resume workout" : "Pause workout") {
                model.save(change: paused ? .resume : .pause) { tx, stamp in
                    if paused { try tx.resumeWorkout(stamp) }
                    else { try tx.pauseWorkout(stamp) }
                }
            }
            .buttonStyle(.bordered)
        }
    }

    private func clock(_ seconds: Int64) -> String {
        String(format: "%lld:%02lld", seconds / 60, seconds % 60)
    }
}

private struct RestControls: View {
    @Environment(TrainingModel.self) private var model
    let rest: WorkoutRest

    var body: some View {
        Section {
            Text(rest.label).font(.headline)
            Button("Dismiss rest") {
                let sequence = rest.sequence
                model.save { tx, _ in try tx.cancelRest(sequence: sequence) }
            }
            switch model.alerts.state {
            case .available:
                Button("Enable rest alerts") { Task { await model.alerts.enable() } }
            case .enabled:
                Label("Rest alerts enabled", systemImage: "bell")
            case .denied:
                Text("Rest alerts are off in Settings. The timer still works here.")
            case .failed:
                Button("Retry rest alerts") { Task { await model.alerts.enable() } }
            }
        } header: {
            Text("Rest")
        }
    }
}

private struct SetEntry: View {
    @Environment(TrainingModel.self) private var model
    let title: String
    let plan, exercise: RecordValue
    @State private var weight = ""
    @State private var reps = ""
    @FocusState private var focused: Bool

    var body: some View {
        let goal = Goals.effective(plan)
        let w = weight.isEmpty ? goal["weight"].number : weight.weight
        let r = reps.isEmpty ? goal["reps"].int : reps.repCount(allowZero: true)
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text(plan.summary(unit: exercise.unit))
                if Equipment.perSide(of: exercise)["weight"] == true {
                    Text("Weight per side").foregroundStyle(.secondary)
                }
            }
            HStack {
                Text("Weight (\(exercise.unit))")
                TextField(goal["weight"].formatted, text: $weight)
                    .keyboardType(.decimalPad).accessibilityLabel("Actual weight").accessibilityIdentifier("actual.weight")
            }
            .multilineTextAlignment(.trailing).focused($focused)
            HStack {
                Text("Reps")
                TextField(goal["reps"].formatted, text: $reps)
                    .keyboardType(.numberPad).accessibilityLabel("Actual reps").accessibilityIdentifier("actual.reps")
            }
            .multilineTextAlignment(.trailing).focused($focused)
            HStack {
                Button("Log set") {
                    guard let w, let r else { return }
                    focused = false
                    let id = plan.id
                    model.save(logging: true) { tx, stamp in try tx.logSet(plan: id, weight: w, reps: r, stamp) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(w == nil || r == nil)
                Spacer()
                Button("Skip set") {
                    focused = false
                    let id = plan.id
                    model.save(logging: true) { tx, stamp in try tx.skipSet(plan: id, stamp) }
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
            .disabled(model.blockingRepeatTap)
        }
    }
}

private struct CorrectDurationView: View {
    @Environment(TrainingModel.self) private var model
    let request: DurationCorrection
    @State private var minutes = ""

    private var activeMs: Int64? {
        guard let value = Int64(minutes.trimmed), (0...WorkoutTimes.maxActive / 60_000).contains(value) else {
            return nil
        }
        return value * 60_000
    }

    var body: some View {
        Form {
            Section {
                if request.rewoundDuringPause {
                    Text("The clock moved back during your pause. Enter your training time to use the finish tap as the end.")
                } else if request.needsNewStart {
                    Text("The clock moved back before this workout started. Enter your training time to correct the start.")
                } else {
                    Text("The timer ran for more than seven days. Enter the time you spent training to finish this workout.")
                }
                TextField("Active minutes", text: $minutes).keyboardType(.numberPad)
            } footer: {
                if request.needsNewStart {
                    Text("Enter 0 to 10,080 whole minutes. The workout will start that many minutes before you tapped Finish. Logged sets will stay unchanged.")
                } else {
                    Text("Enter 0 to 10,080 whole minutes. Your start and finish times and logged sets will stay the same.")
                }
            }
            Button("Save and finish") {
                guard let activeMs else { return }
                let correction = request
                model.save { tx, stamp in
                    try tx.finishWorkout(stamp, correcting: correction, activeMs: activeMs)
                }
            }
            .disabled(activeMs == nil)
        }
        .disabled(model.saving)
        .navigationTitle("Correct active time")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { model.correction = nil }.disabled(model.saving)
            }
            ToolbarItem(placement: .keyboard) { DismissKeyboard() }
        }
        .modifier(SaveFailureAlert(inEditor: true))
    }
}
