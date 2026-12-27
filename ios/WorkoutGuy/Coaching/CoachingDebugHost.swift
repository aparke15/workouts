#if DEBUG
import SwiftUI
import WorkoutDomain
import WorkoutSync

extension View {
    /// Replace the entire training root so its launch and sync tasks never
    /// mount alongside the in-memory coaching fixture.
    @MainActor @ViewBuilder
    func coachingTestRoot(offline: Bool, theme: AppTheme, model: TrainingModel) -> some View {
        if offline, TrainingDebug.testing, let scenario = CoachingDebugHost.scenario {
            CoachingDebugHost(scenario: scenario)
                .workoutAppTheme(theme, model: model)
        } else {
            self
        }
    }
}

/// DEBUG only: the coaching screens over the offline synthetic server, with
/// a fresh temporary store per launch. Launch with `-coachingScenario <name>`
/// (trainer, trainerInClient, client, dualRole, offline). "Act as" swaps the
/// identity on the same server, so both directions can be seen in one run.
/// Never compiled into Release; never touches the network or Keychain.
struct CoachingDebugHost: View {
    static var scenario: CoachingScenario? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-coachingScenario"), args.indices.contains(i + 1) else { return nil }
        return CoachingScenario(rawValue: args[i + 1])
    }

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: CoachingFixtures.zone)!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()

    @State var scenario: CoachingScenario
    @State private var server = CoachingFixtures.server()
    @State private var directory = FileManager.default.temporaryDirectory
        .appending(path: "coaching-host/\(UUID().uuidString)")
    @State private var model: CoachingModel?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Group {
                if let model {
                    CoachingEntryView(notes: notes).environment(model)
                } else if failed {
                    ContentUnavailableView("This scenario didn’t open", systemImage: "xmark.octagon")
                        .accessibilityIdentifier("coaching.host.failed")
                } else {
                    ProgressView("opening \(scenario.rawValue)")
                }
            }
            .navigationTitle("Coaching \(scenario.rawValue)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Act as") {
                        ForEach(CoachingScenario.allCases, id: \.self) { option in
                            Button(option.rawValue) { scenario = option }
                                .accessibilityIdentifier("coaching.host.\(option.rawValue)")
                        }
                    }
                    .accessibilityIdentifier("coaching.host.actAs")
                }
            }
        }
        .task(id: scenario) { await open() }
    }

    /// Sam's shoulder note (fixtures): the trainer answers it, the client reads the answer.
    private var notes: [CoachingEntryView.NoteRef] {
        switch scenario {
        case .trainerInClient, .client: [.init(exercise: "e-sam-press", name: "Overhead press", week: 5)]
        default: []
        }
    }

    private func open() async {
        model = nil
        failed = false
        server.setOnline(true)
        do {
            let authority = try await scenario.make(in: directory, server: server)
            if scenario == .trainer, ProcessInfo.processInfo.arguments.contains("-coachingFailRileyOnce") {
                server.failNextPush(in: "space-riley")
            }
            let coordinator = CoachingCoordinator(authority: authority, calendar: Self.calendar,
                                                  ids: SyntheticIDs(prefix: "host-\(scenario.rawValue)"),
                                                  now: { CoachingFixtures.now })
            model = CoachingModel(coordinator: coordinator, calendar: Self.calendar, now: { CoachingFixtures.now })
        } catch {
            failed = true
        }
    }
}
#endif
