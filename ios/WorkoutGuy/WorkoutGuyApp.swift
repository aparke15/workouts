import SwiftUI
import WorkoutDomain
import WorkoutStore

@main
struct WorkoutGuyApp: App {
    private var checkingLaunch = false
    @Environment(\.scenePhase) private var phase
    @State private var model = TrainingModel()
    @State private var clockRevision = 0
    @State private var showBackups = false

    private struct DeadlineTaskID: Equatable {
        let rest: WorkoutRest?
        let clockRevision: Int
    }

    init() {
        #if DEBUG
        checkingLaunch = TrainingDebug.checkOfflineLaunch()
        #endif
    }

    var body: some Scene {
        @Bindable var model = model
        WindowGroup {
            NavigationStack {
                VStack(spacing: 0) {
                    HStack {
                        Image(systemName: "dumbbell.fill").foregroundStyle(.tint).accessibilityHidden(true)
                        Text("workout guy")
                            .font(.headline).accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("home.title")
                            .accessibilityValue(checkingLaunch ? "Network guard active" : "")
                        Spacer()
                        if model.saving { ProgressView() }
                        if let snapshot = model.snapshot, snapshot.session == nil, model.timerLibrary == nil, snapshot.draft == nil {
                            Button { model.timers() } label: {
                                Label("Timers", systemImage: "timer")
                                    .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            if let lineup = snapshot.lineup {
                                Button { model.editor = .programs(lineup) } label: {
                                    Label("Programs", systemImage: "list.bullet.rectangle")
                                        .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .accessibilityHint("Create, copy, schedule, delete or restore a program")
                            }
                            Button { showBackups = true } label: {
                                Label("Backups", systemImage: "externaldrive")
                                    .labelStyle(.iconOnly)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityIdentifier("home.backups")
                            NavigationLink {
                                HistoryView()
                                    #if DEBUG
                                    .transformEnvironment(\.timeZone) { [zone = model.testHistoryZone] value in
                                        if let zone { value = zone }
                                    }
                                    #endif
                            } label: {
                                Label("History", systemImage: "calendar")
                                    .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                            }
                        }
                    }
                    .padding()
                    if let library = model.timerLibrary {
                        TimersView(library: library).id(model.timerScreenID)
                    } else if let snapshot = model.snapshot {
                        if let program = snapshot.program, let session = snapshot.session,
                           let day = snapshot.workout, let target = snapshot.target {
                            if let interval = session.interval, let run = interval.run, let plan = day.next,
                               let ex = day.exercises.first(where: { $0["id"] == plan["exerciseId"] }),
                               let timer = IntervalTimer(ex["timer"], countdown: interval.countdown) {
                                IntervalRunner(title: day.title(ex), timer: timer, run: run) { command, observedAt in
                                    model.save { tx, _ in
                                        try tx.interval(command, target: target, plan: plan.id, at: observedAt)
                                    }
                                }
                                .id(plan.id)
                            } else {
                                WorkoutView(program: program, day: day, session: session, target: target)
                                .id(model.focusGeneration)
                            }
                        } else if let lineup = snapshot.lineup {
                            if let draft = snapshot.draft {
                                ProgramDraftView(lineup: lineup, program: draft).id(draft.program.id)
                            } else {
                                if let notice = model.recoveryNotice {
                                    ProgramRecoveryNotice(notice: notice, lineup: lineup)
                                }
                                if lineup.schedule.entries.isEmpty {
                                    NewProgramView(lineup: lineup)
                                } else {
                                    ProgramView(lineup: lineup, programs: snapshot.currentPrograms)
                                }
                            }
                        }
                    } else if model.openFailed {
                        ContentUnavailableView {
                            Label("Couldn’t open workouts", systemImage: "externaldrive.badge.exclamationmark")
                        } description: {
                            Text("Your local data is still on this phone.")
                        } actions: {
                            Button("Try again") { Task { await model.open() } }
                        }
                    } else {
                        ProgressView("Opening workouts")
                    }
                }
                // Sheets disable their own forms. Disabling their presenter
                // would also disable Retry on the sheet's failure alert.
                .disabled(model.saving && model.correction == nil && model.editor == nil)
                .sheet(isPresented: $showBackups) { BackupView() }
                // The first import can replace NewProgramView. Keep its
                // confirmation and export list attached to the stable parent.
                .sheet(isPresented: $model.showProgramFiles) { ProgramFilesView() }
                .sheet(item: $model.editor) { editor in
                    NavigationStack {
                        ProgramEditor(program: editor.programID ?? model.snapshot?.program?.program.id ?? SlotID.oneOffs, editor: editor)
                    }
                    .interactiveDismissDisabled(model.saving)
                }
                .modifier(SaveFailureAlert(inEditor: false))
                .alert("Workout changed", isPresented: $model.unsupportedMetric) {
                    Button("OK", role: .cancel) {}
                } message: { Text("The set or exercise changed. Check the updated workout before logging again.") }
                .alert("Timers changed", isPresented: $model.timersChanged) {
                    Button("OK", role: .cancel) {}
                } message: {
                    if model.timerEditor?.isCopy == true {
                        Text("The original changed. Your draft is available to save as a new copy.")
                    } else if model.timerEditor != nil {
                        Text("Nothing was saved or started. Review your draft before trying again.")
                    } else {
                        Text("Check the latest timers before trying again.")
                    }
                }
                .alert("Plates changed", isPresented: $model.platesChanged) {
                    Button("OK", role: .cancel) {}
                } message: { Text("Review the latest bar and plate choices before saving again.") }
                .alert("Couldn’t save program", isPresented: Binding(
                    get: { model.draftProblem != nil }, set: { if !$0 { model.draftProblem = nil } }
                )) {
                    Button("OK", role: .cancel) {}
                } message: { Text(model.draftProblem ?? "") }
                .alert("Programs changed", isPresented: $model.lineupChanged) {
                    Button("OK", role: .cancel) {}
                } message: { Text("Check the latest lineup before trying again.") }
                .task { await model.open() }
                // Read the bundled exercise library off the main thread before a name is typed.
                .task { await Task.detached(priority: .utility) { _ = ExerciseLibrary.builtIn }.value }
            }
            .environment(model)
            .onChange(of: phase) {
                if phase == .active { model.activate() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                clockRevision += 1
                if phase == .active { model.activate() }
            }
            // The timing row may be scrolled offscreen. Sleep to the deadline,
            // recalculating if the clock moved back before waking.
            .task(id: DeadlineTaskID(rest: phase == .active ? model.snapshot?.session?.runningRest : nil,
                                     clockRevision: clockRevision)) {
                guard phase == .active, let rest = model.snapshot?.session?.runningRest else { return }
                while !Task.isCancelled {
                    let now = TrainingModel.now
                    if now >= rest.deadline {
                        model.alerts.tick(rest, at: now)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(rest.deadline - now))
                }
            }
        }
    }
}
