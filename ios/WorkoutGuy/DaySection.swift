import SwiftUI
import WorkoutDomain
import WorkoutStore

struct DaySection: View {
    @Environment(TrainingModel.self) private var model
    let program: TrainingProgram
    let day: RecordValue
    let week: Int
    let context: String?
    let suggested: Bool
    var lineup: ProgramLineup?

    var body: some View {
        let training = program.day(day.id, week: week)
        let name = day["name"].text ?? ""
        let id = program.program.id
        let supported = training.supportsPhoneLogging
        let state = program.progress.skipState(day: day.id, week: week)
        Section {
            ForEach(training.exercises, id: \.id) { exercise in
                let plans = training.plans.filter { $0["exerciseId"].key == exercise.id && training.logs[$0.id] == nil }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(training.title(exercise)).font(.headline)
                        Spacer()
                        if supported, let metric = exercise.phoneMetric, metric != .interval {
                            let last = SetChoice.named(SetRules.lastSetFor(metric.rawValue, exercise["lastSet"].text))
                            Menu {
                                ForEach([SetChoice.normal] + SetRules.allowedLastSet(metric.rawValue).compactMap(SetChoice.init(rawValue:)), id: \.self) { option in
                                    Button(option.title) {
                                        model.save { tx, stamp in
                                            try tx.planLastSet(program: id, exercise: exercise, type: option, stamp)
                                        }
                                    }.accessibilityHint(option.hint)
                                }
                            } label: {
                                Text("Last set · \(last.title)").frame(minHeight: 44)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("\(training.title(exercise)), last set each week, \(last.title)")
                        }
                    }
                    if exercise["metric"] != "interval", let title = exercise["name"].text {
                        ExerciseGuideButton(name: title, identifier: "guide.program.\(exercise.id.string ?? title)")
                    }
                    ForEach(supported ? plans : [], id: \.id) { plan in
                        Text(plan.plannedSummary(for: exercise, in: training.plans)).font(.subheadline)
                    }
                    if supported, !plans.isEmpty, exercise.phoneMetric != .interval {
                        Button("Set manual goal") { model.editor = .goal(id, exercise, plans, training.plans) }
                            .buttonStyle(.borderless)
                    }
                }
                if let index = training.exercises.firstIndex(of: exercise), index + 1 < training.exercises.count {
                    let next = training.exercises[index + 1]
                    let linked = Supersets.linked(exercise, next)
                    Button(linked ? "Unlink superset" : "Superset with next", systemImage: linked ? "link.badge.plus" : "link") {
                        model.save { tx, stamp in
                            try tx.linkToNext(program: id, day: day.id, week: week, exercise: exercise.id,
                                              next: next.id, link: !linked, stamp)
                        }
                    }
                }
            }
            Button("Add exercise", systemImage: "plus") { model.editor = .exercise(id, day.id) }
                .accessibilityLabel(context.map { "Add exercise to \(name), \($0)" } ?? "Add exercise to \(name)")
            if program.program["draft"] == true {
                if let note = day["notes"].text { Text(note).foregroundStyle(.secondary) }
            } else if !supported, training.next != nil {
                Text("This day contains a set the phone cannot log.")
            } else if training.next != nil {
                Button("Start workout", systemImage: "play.fill") {
                    let dayID = day.id, number = week
                    model.save { tx, stamp in
                        try tx.startWorkout(program: id, day: dayID, week: number, stamp)
                    }
                }
                .accessibilityLabel(context.map { "Start \(name), \($0)" } ?? "Start \(name)")
                .buttonStyle(.borderedProminent)
            } else if case .skipped = state {
                Label("Skipped this week", systemImage: "forward.end")
            } else if !training.plans.isEmpty {
                Label("Done this week", systemImage: "checkmark.circle")
            }
            if let lineup {
                WorkoutSkipControls(lineup: lineup, program: program, day: day, week: week, state: state)
            }
        } header: {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.headline)
                if let context { Text(context) }
                if suggested { Label("Up next", systemImage: "arrow.right.circle") }
            }
            .textCase(nil)
        }
    }
}
