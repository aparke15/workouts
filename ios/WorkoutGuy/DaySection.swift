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

    @State private var expanded = false
    @Environment(\.workoutTheme) private var theme
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let training = program.day(day.id, week: week)
        let name = day["name"].text ?? ""
        if lineup == nil {
            Section {
                exercises
                if let note = day["notes"].text { Text(note).foregroundStyle(.secondary) }
            } header: {
                Text(name).font(.headline).textCase(nil)
            }
        } else {
            WorkoutCard(active: suggested) {
                VStack(alignment: .leading, spacing: 10) {
                    if training.exercises.isEmpty {
                        Text(name).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                        if let context { Text(context).font(.subheadline) }
                    } else {
                        Button {
                            expanded.toggle()
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    if suggested {
                                        Label("Up next", systemImage: "arrow.right.circle")
                                            .font(.subheadline.bold()).foregroundStyle(theme.hit)
                                    }
                                    Text(name).font(.title3.bold())
                                    if let context { Text(context).font(.subheadline) }
                                    let count = training.exercises.count
                                    Text("\(count) \(count == 1 ? "exercise" : "exercises") \u{00B7} \(training.plans.count) \(training.plans.count == 1 ? "set" : "sets")")
                                        .font(.subheadline).foregroundStyle(theme.dim)
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                    .foregroundStyle(theme.dim).accessibilityHidden(true)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                        .accessibilityHint("Show or hide exercises and editing controls")
                        .accessibilityIdentifier("workout.preview.\(day.id.string ?? name)")
                    }
                    actions
                    if expanded || training.exercises.isEmpty {
                        Divider()
                        exercises
                            .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small))
                    }
                }
            }
            .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    private var actions: some View {
        let training = program.day(day.id, week: week)
        let name = day["name"].text ?? ""
        let id = program.program.id
        let supported = training.supportsPhoneLogging
        let state = program.progress.skipState(day: day.id, week: week)
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
        return layout {
            if !supported, training.next != nil {
                Text("This day contains a set the phone cannot log.")
            } else if training.next != nil {
                Button {
                    let dayID = day.id, number = week
                    model.save { tx, stamp in
                        try tx.startWorkout(program: id, day: dayID, week: number, stamp)
                    }
                } label: {
                    WorkoutActionLabel(title: "Start workout", icon: "play.fill")
                }
                .accessibilityLabel(context.map { "Start \(name), \($0)" } ?? "Start \(name)")
                .buttonStyle(WorkoutButtonStyle(variant: suggested ? .primary : .secondary, size: .small))
            } else if case .skipped = state {
                Label("Skipped this week", systemImage: "forward.end")
            } else if !training.plans.isEmpty {
                Label("Done this week", systemImage: "checkmark.circle")
            }
            if let lineup {
                WorkoutSkipControls(lineup: lineup, program: program, day: day, week: week, state: state)
            }
        }
        .buttonStyle(WorkoutButtonStyle(variant: .ghost, size: .small))
    }

    private var exercises: some View {
        let training = program.day(day.id, week: week)
        let name = day["name"].text ?? ""
        let id = program.program.id
        let supported = training.supportsPhoneLogging
        return Group {
            ForEach(training.exercises, id: \.id) { exercise in
                let plans = training.plans.filter { $0["exerciseId"].key == exercise.id && training.logs[$0.id] == nil }
                VStack(alignment: .leading, spacing: 6) {
                    Text(training.title(exercise)).font(.headline).fixedSize(horizontal: false, vertical: true)
                    let controls = size.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                        : AnyLayout(HStackLayout(spacing: 16))
                    controls {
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
                            .tint(theme.ink)
                            .accessibilityLabel("\(training.title(exercise)), last set each week, \(last.title)")
                        }
                        if exercise["metric"] != "interval", let title = exercise["name"].text {
                            ExerciseGuideButton(name: title, identifier: "guide.program.\(exercise.id.string ?? title)")
                        }
                    }
                    ForEach(supported ? plans : [], id: \.id) { plan in
                        Text(plan.plannedSummary(for: exercise, in: training.plans)).font(.subheadline)
                    }
                    if supported, !plans.isEmpty, exercise.phoneMetric != .interval {
                        Button {
                            model.editor = .goal(id, exercise, plans, training.plans)
                        } label: {
                            Text("Set manual goal").frame(minHeight: 44)
                        }
                        .buttonStyle(.borderless)
                        .tint(theme.ink)
                    }
                }
                if let index = training.exercises.firstIndex(of: exercise), index + 1 < training.exercises.count {
                    let next = training.exercises[index + 1]
                    let linked = Supersets.linked(exercise, next)
                    Button {
                        model.save { tx, stamp in
                            try tx.linkToNext(program: id, day: day.id, week: week, exercise: exercise.id,
                                              next: next.id, link: !linked, stamp)
                        }
                    } label: {
                        WorkoutActionLabel(title: linked ? "Unlink superset" : "Superset with next",
                                           icon: linked ? "link.badge.plus" : "link")
                    }
                }
            }
            Button {
                expanded = true
                model.editor = .exercise(id, day.id)
            } label: {
                WorkoutActionLabel(title: "Add exercise", icon: "plus")
            }
            .accessibilityLabel(context.map { "Add exercise to \(name), \($0)" } ?? "Add exercise to \(name)")
        }
    }
}
