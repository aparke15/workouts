import SwiftUI
import WorkoutDomain
import WorkoutStore

@main
struct WorkoutGuyApp: App {
    private var checkingLaunch = false
    @Environment(\.scenePhase) private var phase
    @State private var model = TrainingModel()

    init() {
        #if DEBUG
        checkingLaunch = ProcessInfo.processInfo.arguments.contains("-checkOfflineLaunch")
        if checkingLaunch { precondition(URLProtocol.registerClass(LaunchNetworkGuard.self)) }
        #endif
    }

    var body: some Scene {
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
                    }
                    .padding()
                    if let snapshot = model.snapshot {
                        if let program = snapshot.program {
                            if let session = snapshot.session, let day = snapshot.workout {
                                WorkoutView(program: program, day: day, session: session)
                            } else {
                                ProgramView(program: program)
                            }
                        } else {
                            NewProgramView()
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
                .disabled(model.saving)
                .modifier(SaveFailureAlert(inEditor: false))
                .task { await model.open() }
            }
            .environment(model)
            .onChange(of: phase) {
                if phase == .active { model.alerts.refresh() }
            }
        }
    }
}

/// Present only from the currently visible view, including a program sheet.
struct SaveFailureAlert: ViewModifier {
    @Environment(TrainingModel.self) private var model
    let inEditor: Bool

    func body(content: Content) -> some View {
        let presented = Binding(
            get: { model.showFailure && (model.editor != nil || model.correction != nil) == inEditor },
            set: { model.showFailure = $0 }
        )
        content.alert("Couldn’t save", isPresented: presented, presenting: model.retry) { retry in
            Button("Retry") { retry() }
            Button("Cancel", role: .cancel) { model.retry = nil }
        } message: { _ in
            Text("Nothing changed. Check your entries and free space, then try again.")
        }
    }
}

private struct RandomIDs: IDSource {
    func nextID() -> String { UUID().uuidString.lowercased() }
}

@MainActor @Observable
final class TrainingModel {
    let alerts = RestAlerts()
    private var store: WorkoutStore?
    private var space: ShownSpace?
    private(set) var snapshot: TrainingSnapshot?
    private(set) var saving = false
    private(set) var openFailed = false
    var showFailure = false
    var retry: (() -> Void)?
    var editor: Editor?
    var correction: DurationCorrection?
    private(set) var blockingRepeatTap = false
    #if DEBUG
    static var testing: Bool {
        UUID(uuidString: ProcessInfo.processInfo.environment["WORKOUT_TEST_ID"] ?? "") != nil
    }
    private var failNextPause = ProcessInfo.processInfo.arguments.contains("-failFirstPause")
    private var failNextLog = ProcessInfo.processInfo.arguments.contains("-failFirstLog")
    #endif

    static var now: Int64 {
        #if DEBUG
        if testing, let at = Int64(ProcessInfo.processInfo.environment["WORKOUT_TEST_NOW"] ?? "") { return at }
        #endif
        return Int64(Date.now.timeIntervalSince1970 * 1000)
    }

    func open() async {
        guard snapshot == nil else { return }
        openFailed = false
        do {
            var folder = URL.applicationSupportDirectory
            #if DEBUG
            if let name = ProcessInfo.processInfo.environment["WORKOUT_TEST_ID"], let id = UUID(uuidString: name) {
                folder.append(path: "UITests/\(id.uuidString)")
            }
            #endif
            let directory = folder
            let writer = try await Task.detached {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                return try WorkoutStore(url: directory.appending(path: "workouts.sqlite"))
            }.value
            // A return to the local space can have a newer generation.
            // This offline app cannot authorize access to an account.
            let shown = try await writer.shownSpace()
            guard shown.owner == .anonymous, shown.id == ShownSpace.local.id else {
                throw StoreError.wrongSpace
            }
            snapshot = try await writer.command(in: shown) { try $0.trainingSnapshot() }
            space = shown
            store = writer
            alerts.update(snapshot?.session)
        } catch StoreError.wrongSpace {
            alerts.update(nil)
            openFailed = true
        } catch {
            openFailed = true
        }
    }

    typealias Mutation = @Sendable (borrowing StoreCommand, TrainingWrite) throws -> Void

    func save(logging: Bool = false, pausing: Bool = false, _ mutation: @escaping Mutation) {
        guard let store, let space, !saving else { return }
        saving = true
        retry = nil
        #if DEBUG
        let inject = (logging && failNextLog) || (pausing && failNextPause)
        if logging { failNextLog = false }
        if pausing { failNextPause = false }
        #endif
        let stamp = TrainingWrite(at: Self.now, ids: RandomIDs())
        Task {
            defer { saving = false }
            do {
                let committed = try await store.command(in: space) { tx in
                    try mutation(tx, stamp)
                    #if DEBUG
                    if inject { throw CocoaError(.fileWriteOutOfSpace) }
                    #endif
                    return try tx.trainingSnapshot()
                }
                // The next button may appear under the same finger before
                // the second tap arrives. Keep this gate outside SetEntry's
                // plan identity and leave numeric entry and retry available.
                if logging {
                    blockingRepeatTap = true
                    Task {
                        try? await Task.sleep(for: .milliseconds(500))
                        blockingRepeatTap = false
                    }
                }
                snapshot = committed
                alerts.update(committed.session)
                editor = nil
                correction = nil
            } catch let request as DurationCorrection {
                correction = request
            } catch {
                retry = { [weak self] in self?.save(logging: logging, pausing: pausing, mutation) }
                showFailure = true
            }
        }
    }
}

#if DEBUG
/// Stop a guarded launch before Foundation can send an HTTP request.
private final class LaunchNetworkGuard: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.scheme == "https" || request.url?.scheme == "http"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { fatalError("Unexpected HTTP request during offline launch") }
    override func stopLoading() {}
}
#endif
