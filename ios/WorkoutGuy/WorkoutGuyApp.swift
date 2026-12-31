import SwiftUI
import WorkoutDomain
import WorkoutStore
import WorkoutSync

@main
struct WorkoutGuyApp: App {
    private var checkingLaunch = false
    @Environment(\.scenePhase) private var phase
    @State private var model = TrainingModel()
    @State private var account = AccountModel()
    /// One coaching model for the Account entry and the workout's note replies.
    @State private var coaching = CoachingModel(coordinator: nil, now: { TrainingModel.now })
    @State private var appTheme = AppTheme()
    @State private var clockRevision = 0
    @State private var tab = WorkoutTab.workout
    /// The page that the header is about. Its height differs between pages. On iOS 18, a page that opens
    /// in the same moment as its height changes takes touches only down to the old height, so the header
    /// changes just after the page.
    @State private var headerTab = WorkoutTab.workout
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
                    let browsing = model.snapshot?.lineup != nil && model.snapshot?.session == nil
                        && model.timerLibrary == nil && model.snapshot?.draft == nil
                    if model.snapshot?.session == nil || model.snapshot?.session?.interval?.run != nil {
                        HStack {
                            if browsing && headerTab != .workout {
                                Text(headerTab.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                                    .accessibilityIdentifier("heading.\(headerTab.rawValue)")
                            } else {
                                Image(systemName: "dumbbell.fill").foregroundStyle(.themeHit).accessibilityHidden(true)
                                Text("workout guy")
                                    .font(.headline).accessibilityAddTraits(.isHeader)
                                    .accessibilityIdentifier("home.title")
                                    .accessibilityValue(checkingLaunch ? "Network guard active" : "")
                            }
                            Spacer()
                            if model.saving { ProgressView() }
                            if account.snapshot.phase == .ready, model.store?.isLocal == false {
                                Button { tab = .account } label: {
                                    // Inside the label, or only the text takes taps.
                                    SyncStatusRow().frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint("Opens Account")
                                .accessibilityIdentifier("account.openSync")
                            }
                            if browsing, headerTab == .workout, let lineup = model.snapshot?.lineup {
                                WorkoutTools(lineup: lineup, showBackups: $showBackups)
                            }
                        }
                        .padding()
                        if browsing, headerTab == .workout { AccountSpaceChip() }
                    }
                    if account.gatesTraining(model) {
                        AccountGateView()
                    } else if let library = model.timerLibrary {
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
                                WorkoutView(program: program, day: day, session: session, target: target, checkingLaunch: checkingLaunch)
                                .id(model.focusGeneration)
                            }
                        } else if snapshot.session == nil, let lineup = snapshot.lineup {
                            if let draft = snapshot.draft {
                                ProgramDraftView(lineup: lineup, program: draft).id(draft.program.id)
                            } else {
                                WorkoutTabs(tab: $tab, showBackups: $showBackups, lineup: lineup,
                                            programs: snapshot.currentPrograms)
                                    .id(model.scopeRevision)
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
                .disabled(model.saving && model.correction == nil && model.editor == nil && model.historyEditor == nil)
                // Undo for corrections, deletion and early finish. It floats, so nothing moves.
                .modifier(CorrectionFeedback())
                .onChange(of: model.historyRevision) {
                    // A committed file restore can replace the entire lineup.
                    if showBackups { tab = .workout }
                }
                // A sheet about one account or space must not outlive it.
                .onChange(of: model.scopeRevision) { showBackups = false }
                .modifier(AccountSpaces())
                .modifier(AccountDeletion())
                .modifier(AccountCoaching())
                .onChange(of: tab) { DispatchQueue.main.async { headerTab = tab } }
                .onChange(of: account.switches) {
                    // Stay put if the person has moved on (web Spaces.act).
                    if tab == .account { tab = .workout }
                }
                .sheet(isPresented: $showBackups) { BackupView() }
                // The first import can replace NewProgramView. Keep its
                // confirmation and export list attached to the stable parent.
                .sheet(isPresented: $model.showProgramFiles) { ProgramFilesView() }
                .sheet(item: $model.editor) { editor in
                    NavigationStack {
                        ProgramEditor(program: editor.programID ?? model.snapshot?.program?.program.id ?? SlotID.oneOffs, editor: editor)
                    }
                    .interactiveDismissDisabled(model.saving)
                    .modifier(SaveFailureAlert(inEditor: true))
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
                .task {
                    await model.open()
                    await account.start(model)
                }
                // Read the bundled exercise library off the main thread before a name is typed.
                .task { await Task.detached(priority: .utility) { _ = ExerciseLibrary.builtIn }.value }
                .workoutAppTheme(appTheme, model: model)
            }
            .environment(model)
            .environment(account)
            .environment(coaching)
            .onChange(of: phase, initial: true) {
                // Under Control Center or a call the app is still in front,
                // and iOS shows no alert for it.
                if phase == .background { model.alerts.appLeft() }
                else { model.alerts.appOpened(at: TrainingModel.now) }
                if phase == .active { model.activate() }
            }
            // The scene can become active while the store is opening. Observe both
            // inputs here instead of using the launch task's captured scene phase.
            .onChange(of: account.configured && phase == .active, initial: true) { _, active in
                account.activate(active)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                clockRevision += 1
                if phase == .active { model.activate() }
            }
            // The timing row may be scrolled offscreen. Sleep to the deadline,
            // recalculating if the clock moved back before waking.
            .task(id: DeadlineTaskID(rest: phase != .background ? model.snapshot?.session?.runningRest : nil,
                                     clockRevision: clockRevision)) {
                guard phase != .background, let rest = model.snapshot?.session?.runningRest else { return }
                while !Task.isCancelled {
                    let now = TrainingModel.now
                    if now >= rest.deadline {
                        model.alerts.tick(rest, at: now)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(rest.deadline - now))
                }
            }
            #if DEBUG
            .coachingTestRoot(offline: checkingLaunch, theme: appTheme, model: model)
            #endif
        }
    }
}
