import SwiftUI
import WorkoutDomain
import WorkoutStore

struct ExerciseHistorySheet: View {
    let history: RepsHistory?
    var period: String?
    var allowsCorrections = false
    @Environment(TrainingModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workoutTheme) private var theme
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.timeZone) private var zone
    @State private var editing: Selection?
    @State private var saved = false

    private struct Selection: Identifiable {
        let log: RecordValue
        var id: RecordKey { log.id }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let history {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            header(history)
                            ExerciseTrendChart(history: history)
                            if history.metric != "interval" {
                                ExerciseGuideButton(name: history.name, identifier: "guide.progress.\(history.name)", fullRow: true)
                            }
                            records(history)
                            Text("Sessions").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                                .accessibilityIdentifier("history.sessions")
                            HistoryRows(history.sessions, spacing: 16) { session in
                                ExerciseSessionCard(history: history, session: session,
                                                    editable: allowsCorrections) { log in
                                    editing = Selection(log: log)
                                }
                            }
                        }
                        .padding()
                    }
                } else {
                    ContentUnavailableView("No exercise history", systemImage: "chart.xyaxis.line",
                                           description: Text("Log a set to see your results here."))
                }
            }
            .foregroundStyle(theme.ink)
            .background(theme.base)
            .navigationTitle("Exercise history")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("history.done")
                }
            }
        }
        .tint(theme.ink)
        .exerciseGuides()
        // Attach to the sheet itself. Clearing the last set can remove its row and the entire history.
        .sheet(item: $editing, onDismiss: {
            // Return to the filtered Progress list so the user can reach the Undo action.
            if saved { dismiss() }
        }) { selected in
            NavigationStack {
                SetCorrectionView(log: selected.log, onDone: { saved = true })
                    .keyboardDone("correction.keyboard.done")
            }
            .interactiveDismissDisabled(model.saving)
        }
    }

    private func header(_ history: RepsHistory) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(history.name).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("history.name")
            if let first = history.sessions.last {
                let since = HistoryText.date(first.date, zone: zone)
                Text("\(HistoryText.sessionCount(history.sessions.count)) since \(since)")
                    .font(.subheadline).foregroundStyle(theme.dim)
            }
            if history.sessions.contains(where: { $0.metric == "weight_reps" && $0.sourceUnit != history.unit }) {
                Text("Charts and records use \(history.unit). Sessions keep the weights as logged.")
                    .font(.footnote).foregroundStyle(theme.dim)
            }
            if let first = history.sessions.first, history.sessions.contains(where: {
                $0.perSide != first.perSide || $0.weightPerSide != first.weightPerSide
            }) {
                Text("Some sets were logged per side. Values follow each session’s counting method.")
                    .font(.footnote).foregroundStyle(theme.dim)
            }
        }
    }

    @ViewBuilder
    private func records(_ history: RepsHistory) -> some View {
        let records = history.records
        if !records.isEmpty {
            Text(period.map { "Records · \($0)" } ?? "Personal records")
                .font(.title3.bold()).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("history.records")
            let count = size.isAccessibilitySize ? 1 : 2
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                ForEach(Array(stride(from: 0, to: records.count, by: count)), id: \.self) { index in
                    GridRow {
                        ForEach(records[index...].prefix(count), id: \.measure) { point in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(point.measure.recordLabel).font(.footnote.bold()).foregroundStyle(theme.dim)
                                Text(HistoryText.value(point, unit: history.unit))
                                    .font(.headline).monospacedDigit()
                                Text(HistoryText.date(point.session.date, zone: zone)).font(.caption).foregroundStyle(theme.dim)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                            .background(theme.panel, in: .rect(cornerRadius: 16))
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("history.record.\(point.measure.rawValue)")
                        }
                    }
                }
            }
        }
    }
}

private struct ExerciseSessionCard: View {
    let history: RepsHistory
    let session: RepsHistory.Session
    @Environment(\.dynamicTypeSize) private var textSize
    let editable: Bool
    let edit: (RecordValue) -> Void
    @Environment(\.workoutTheme) private var theme
    @Environment(\.timeZone) private var zone

    var body: some View {
        WorkoutCard {
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(HistoryText.date(session.date, zone: zone)).font(.headline)
                    let details = textSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                        : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
                    details {
                        Text("\(session.program) · Week \(session.week)").foregroundStyle(theme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("Work sets · \(session.workCount)")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.subheadline)
                    if history.mixed { Text(HistoryText.metric(session.metric)).font(.subheadline) }
                    if session.volume > 0 {
                        let unit = history.unit + (session.weightPerSide ? " per side" : "")
                        Text("Volume · \(HistoryText.number(session.volume)) \(unit)").font(.subheadline)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("history.session.\(session.id.string ?? "")")
                Divider()
                let warmups = session.logs.filter { $0["type"] == "warmup" }
                let work = session.logs.filter { $0["type"] != "warmup" }
                ForEach(Array((warmups + work).enumerated()), id: \.element.id) { index, log in
                    let result = HistoryText.result(log, session: session)
                    let display = Text(result).monospacedDigit()
                        .foregroundStyle(log["type"] == "warmup" ? theme.dim : theme.ink)
                    if editable {
                        Button { edit(log) } label: {
                            HStack {
                                display
                                Spacer(minLength: 8)
                                Image(systemName: "pencil").foregroundStyle(theme.dim)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Correct set, \(result)")
                        .accessibilityValue("Entry \(index + 1) of \(session.logs.count)")
                        .accessibilityIdentifier("history.correct.\(log.id.string ?? "")")
                    } else {
                        display
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Opened inside a sheet so the editor and all its unsaved fields stay alive.
struct EditorHistoryButton: View {
    var exercise: RecordValue?
    @State private var open = false

    var body: some View {
        Button("Exercise history", systemImage: "clock.arrow.circlepath") { open = true }
            .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small))
            .accessibilityIdentifier("editor.history")
            .sheet(isPresented: $open) { CurrentExerciseHistory(exercise: exercise).workoutSheet() }
    }
}

/// Open an individual lift from the logger or the full list while editing.
struct CurrentExerciseHistory: View {
    let exercise: RecordValue?
    @Environment(TrainingModel.self) private var model
    @Environment(\.calendar) private var calendar
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workoutTheme) private var theme
    @State private var history: WorkoutHistory?
    @State private var failed = false
    @State private var retry = 0
    @FocusState private var searchFocus: String?

    private struct Load: Equatable {
        let revision: Int
        let retry: Int
    }

    var body: some View {
        Group {
            if let history {
                if let exercise {
                    let key = RepsHistory.key(exercise["name"].text ?? "", metric: exercise["metric"].text ?? "")
                    ExerciseHistorySheet(history: history.exerciseHistories.first { $0.id == key })
                } else if history.exerciseHistories.isEmpty {
                    ExerciseHistorySheet(history: nil)
                } else {
                    NavigationStack {
                        ScrollView {
                            ExerciseHistoryList(histories: history.exerciseHistories, focus: $searchFocus).padding()
                        }
                        .background(theme.base)
                        .navigationTitle("Exercise history")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done", systemImage: "checkmark") { dismiss() }
                                    .labelStyle(.iconOnly)
                                    .accessibilityIdentifier("history.closeList")
                            }
                        }
                    }
                    .tint(theme.ink)
                }
            } else if failed {
                ContentUnavailableView {
                    Label("Couldn’t load history", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Try again") { retry += 1 }
                }
            } else {
                ProgressView("Loading history")
            }
        }
        .task(id: Load(revision: model.historyRevision, retry: retry)) {
            failed = false
            do {
                let loaded = try await model.history(LocalDates(calendar: calendar))
                try Task.checkCancellation()
                history = loaded
            } catch {
                if !Task.isCancelled {
                    history = nil
                    failed = true
                }
            }
        }
    }
}
