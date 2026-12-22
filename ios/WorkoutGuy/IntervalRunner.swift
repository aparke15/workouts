import AVFoundation
import Combine
import SwiftUI
import WorkoutDomain
import WorkoutStore

struct IntervalRunner: View {
    @Environment(\.scenePhase) private var scene
    @Environment(TrainingModel.self) private var model
    let title: String
    let timer: IntervalTimer
    let run: IntervalRun
    var standalone = false
    let commit: (IntervalCommand, Int64) -> Void
    @State private var firstFinish: Int64?

    @State private var now = TrainingModel.now
    @State private var cues = IntervalCues()
    @State private var confirmEnd = false
    @State private var silent = true
    @State private var player: AVAudioPlayer?
    @State private var previousIdleSetting: Bool?

    private func send(_ command: IntervalCommand) { commit(command, TrainingModel.now) }

    var body: some View {
        let p = run.reading(timer, at: now)
        let phase = p.phase
        let work = phase.kind != "rest" && phase.kind != "ready"
        ScrollView {
            VStack(spacing: 20) {
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                VStack(spacing: 10) {
                    if p.finished {
                        Label(p.completed ? "Timer complete" : "Ended early", systemImage: "flag.checkered")
                            .font(.title.bold())
                        Text(IntervalTimer.clock(p.seconds)).font(.largeTitle.monospacedDigit())
                        if timer.resultKind == "emom" { Text("\(p.emomRounds) rounds completed") }
                    } else {
                        if run.paused { Label("Paused", systemImage: "pause.fill").bold() }
                        Text(name(phase)).font(.title.bold()).accessibilityAddTraits(.isHeader)
                        if let label = phase.label { Text(label).font(.title2) }
                        Text(IntervalTimer.clock(p.left))
                            .font(.system(size: 84, weight: .bold, design: .rounded)).monospacedDigit()
                            .minimumScaleFactor(0.45).lineLimit(1).accessibilityLabel("\(p.left) seconds left")
                        if let round = phase.round, let total = phase.rounds { Text("Round \(round) of \(total)") }
                        if phase.repeats > 1, phase.kind != "ready" {
                            Text("Set \(phase.repetition) of \(phase.repeats)")
                        }
                        if p.index + 1 < timer.phases.count {
                            let next = timer.phases[p.index + 1]
                            Text("Next · \(next.label.map { $0 + " · " } ?? "")\(name(next)) \(IntervalTimer.clock(next.seconds))")
                        }
                        Text("\(IntervalTimer.clock(p.remaining)) total remaining").font(.subheadline)
                    }
                }
                .padding(24).frame(maxWidth: .infinity)
                // A work phase is marked by its name and a heavier accent border.
                // A color wash would cost the text its contrast.
                .background(.themePanel, in: RoundedRectangle(cornerRadius: 24))
                .overlay {
                    RoundedRectangle(cornerRadius: 24)
                        .strokeBorder(work && !p.finished ? AnyShapeStyle(.themeHit) : AnyShapeStyle(.themeLine),
                                      lineWidth: work && !p.finished ? 3 : 1)
                }
                if timer.phases.contains(where: { $0.kind == "amrap" }) {
                    Text("\(run.rounds) rounds").font(.title2.bold())
                    if !p.finished {
                        HStack {
                            Button { send(.control(.subtractRound)) } label: { Image(systemName: "minus") }
                                .accessibilityLabel("One round less").disabled(run.rounds == 0)
                            Button("+1 round") { send(.control(.addRound)) }
                                .buttonStyle(WorkoutButtonStyle(variant: .primary)).disabled(run.rounds == Limits.value)
                        }
                    }
                }
                if p.finished {
                    if !standalone {
                        Text("Review the result and tap Log set to save it.").foregroundStyle(.themeDim)
                    }
                    if run.stopped {
                        Button(standalone ? "Done" : "Use result") { send(.useResult) }.buttonStyle(WorkoutButtonStyle(variant: .primary))
                    } else if let firstFinish, !model.saving {
                        Button("Retry timer finish") { commit(.observeFinish, firstFinish) }
                    } else {
                        ProgressView("Saving timer finish")
                    }
                    if !standalone {
                        Button("Discard timer result", role: .destructive) { send(.cancel) }
                            .buttonStyle(WorkoutButtonStyle(variant: .danger))
                    } else if !run.stopped {
                        Button("Close timer", role: .cancel) { send(.cancel) }
                    }
                } else {
                    VStack(spacing: 12) {
                        HStack {
                            Button(run.paused ? "Resume timer" : "Pause timer") {
                                send(.control(run.paused ? .resume : .pause))
                            }.buttonStyle(WorkoutButtonStyle(variant: .primary))
                            Button("Skip phase") { send(.control(.skip(index: p.index))) }
                        }
                        Button("End timer", role: .destructive) { confirmEnd = true }
                            .buttonStyle(WorkoutButtonStyle(variant: .danger))
                    }
                }
            }
            .padding().buttonStyle(WorkoutButtonStyle(variant: .secondary))
        }
        .alert("End this timer early?", isPresented: $confirmEnd) {
            Button("End early", role: .destructive) { send(.control(.end)) }
            Button("Keep timer", role: .cancel) {}
        }
        .onChange(of: scene, initial: true) {
            silent = !model.freshInterval
            model.freshInterval = false
            refresh()
        }
        .onChange(of: run) { refresh() }
        .onChange(of: model.saving || model.showFailure) {
            if firstFinish == nil { refresh() }
        }
        .onReceive(Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()) { _ in
            if !run.paused && !p.finished { refresh() }
        }
        .onChange(of: scene == .active && !p.finished && !run.paused, initial: true) { _, awake in
            if awake {
                previousIdleSetting = UIApplication.shared.isIdleTimerDisabled
                UIApplication.shared.isIdleTimerDisabled = true
            } else { restoreIdleTimer() }
        }
        .onDisappear { restoreIdleTimer() }
    }

    private func refresh() {
        // Do not observe a superseded run while a control is committing,
        // or replace the pending retry of a failed control.
        guard scene == .active, !model.saving, !model.showFailure else { return }
        now = firstFinish ?? TrainingModel.now
        let reading = run.reading(timer, at: now)
        signal(cues.observe(reading, silent: silent))
        silent = false
        // Capture before dispatch. Retry uses the same instant, including
        // after dismissing the storage alert. This never writes a set log.
        if reading.completed && !run.stopped && firstFinish == nil {
            firstFinish = now
            commit(.observeFinish, now)
        }
    }

    private func name(_ phase: IntervalTimer.Phase) -> String {
        switch phase.kind {
        case "ready": "Get ready"
        case "amrap": "AMRAP"
        case "emom": "EMOM"
        default: phase.kind.capitalized
        }
    }

    private func restoreIdleTimer() {
        if let previousIdleSetting { UIApplication.shared.isIdleTimerDisabled = previousIdleSetting }
        previousIdleSetting = nil
    }

    private func signal(_ changes: [IntervalCues.Cue]) {
        guard let cue = changes.first else { return }
        let sound: Data
        let message: String
        switch cue {
        case .work: sound = TimerTone.data(880, duration: 0.45); message = "Start"
        case .rest: sound = TimerTone.data(440, duration: 0.45); message = "Rest"
        case .count(let n): sound = TimerTone.data(660, duration: 0.12); message = "\(n)"
        case .finish: sound = TimerTone.data(880, duration: 0.2, repeats: 3); message = "Timer complete"
        }
        AccessibilityNotification.Announcement(message).post()
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
        player = try? AVAudioPlayer(data: sound)
        player?.play()
    }
}
