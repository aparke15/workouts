import SwiftUI
import WorkoutDomain
import WorkoutStore

struct WorkoutTiming: View {
    @Environment(TrainingModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @Environment(\.workoutTheme) private var theme
    @Environment(\.dynamicTypeSize) private var size
    @ScaledMetric(relativeTo: .subheadline) private var restWidth = 108.0
    let session: WorkoutSession

    var body: some View {
        let paused = session.pausedAt != nil
        HStack(spacing: 8) {
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                let now = session.pausedAt ?? TrainingModel.now
                let elapsed = clock(session.stopwatch.activeMs(at: now) / 1000)
                VStack(alignment: size.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                    Text(paused ? "Paused \(elapsed)" : elapsed)
                        .font(.title2.bold())
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(paused ? "Paused at \(elapsed)" : "Active \(elapsed)")
                    if let rest = session.rest {
                        let left = rest.secondsLeft(at: now)
                        Text(rest.countdown(at: now, observed: model.alerts.observed == rest)).font(.subheadline.bold())
                            .onChange(of: left == 0, initial: true) {
                                if !paused, left == 0 { model.alerts.tick(rest, at: now) }
                            }
                    } else {
                        Text("No rest").font(.subheadline).foregroundStyle(theme.dim)
                    }
                }
                // Reserve room for "Rest complete" before the countdown starts.
                // Otherwise the adjacent program title can wrap and move Log set.
                .frame(minWidth: size.isAccessibilitySize ? nil : restWidth,
                       maxWidth: size.isAccessibilitySize ? .infinity : nil, alignment: size.isAccessibilitySize ? .leading : .trailing)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            }
            .id(phase)
            Button {
                model.save(change: paused ? .resume : .pause) { tx, stamp in
                    if paused { try tx.resumeWorkout(stamp) }
                    else { try tx.pauseWorkout(stamp) }
                }
            } label: {
                Label(paused ? "Resume workout" : "Pause workout", systemImage: paused ? "play.fill" : "pause.fill")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small, expand: false))
        }
    }

}

private func clock(_ seconds: Int64) -> String {
    String(format: "%lld:%02lld", seconds / 60, seconds % 60)
}

private extension WorkoutRest {
    /// Rounded up, so 0 means over.
    func secondsLeft(at now: Int64) -> Int64 { (remainingMs(at: now) + 999) / 1000 }

    func countdown(at now: Int64, observed: Bool) -> String {
        isExpired || observed || secondsLeft(at: now) == 0 ? "Rest complete" : "Rest \(clock(secondsLeft(at: now)))"
    }
}

/// Repeats the countdown at the top once the header has scrolled away. Log set
/// is pinned to the bottom, so the two never meet. Landscape has no room for both.
struct PinnedRest: ViewModifier {
    @Environment(TrainingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    @Environment(\.verticalSizeClass) private var height
    let session: WorkoutSession
    /// How far the list scrolls before the countdown in the header is gone.
    let headerHeight: CGFloat
    @State private var away = false

    func body(content: Content) -> some View {
        content
            // The bar adds to the inset, so it stays until the header clears it.
            .onScrollGeometryChange(for: Bool.self) { [headerHeight] in
                headerHeight > 0 && $0.contentOffset.y + $0.contentInsets.top > headerHeight
            } action: { away = $1 }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    if away, height != .compact, let rest = session.rest {
                        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                            Text(rest.countdown(at: session.pausedAt ?? TrainingModel.now,
                                                observed: model.alerts.observed == rest))
                                .font(.subheadline.bold()).monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.5)
                                .accessibilityIdentifier("rest.pinned")
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .overlay(alignment: .bottom) { theme.line.frame(height: 1) }
                    }
                }
                .frame(maxWidth: .infinity)
                // Without the bar it's only behind the clock, where the scrolled page would show.
                .background(theme.base)
            }
    }
}

struct RestControls: View {
    @Environment(TrainingModel.self) private var model
    let rest: WorkoutRest
    let paused: Bool

    private func adjust(_ title: String, by seconds: Int64, label: String) -> some View {
        Button(title) {
            let sequence = rest.sequence
            model.save(change: .rest) { tx, stamp in
                try tx.adjustRest(sequence: sequence, bySeconds: seconds, stamp)
            }
        }
        .buttonStyle(WorkoutButtonStyle(variant: .secondary))
        .accessibilityLabel(label)
    }

    var body: some View {
        Section {
            Text(rest.label).font(.headline)
            // As on web, only while the rest is counting down.
            if !paused, !rest.isExpired, model.alerts.observed != rest {
                HStack(spacing: 8) {
                    adjust("−15 sec", by: -15, label: "Take 15 seconds off the rest")
                        .accessibilityIdentifier("rest.less")
                    adjust("+15 sec", by: 15, label: "Add 15 seconds to the rest")
                        .accessibilityIdentifier("rest.more")
                }
                // Otherwise the divider starts at the first button's text.
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            }
            Button("Dismiss rest") {
                let sequence = rest.sequence
                model.save(change: .rest) { tx, _ in try tx.cancelRest(sequence: sequence) }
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
            Text("Rest").foregroundStyle(.themeDim)
        }
    }
}

struct CorrectDurationView: View {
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
        ThemedForm {
            Section {
                if request.rewoundDuringPause {
                    Text("The clock moved back during your pause. Enter your training time to use the finish tap as the end.")
                } else if request.needsNewStart {
                    Text("The clock moved back before this workout started. Enter your training time to correct the start.")
                } else {
                    Text("The timer ran for more than seven days. Enter the time you spent training to finish this workout.")
                }
                TextField("Active minutes", text: $minutes).keyboardType(.numberPad).editsOnTap()
            } footer: {
                Group {
                    if request.needsNewStart {
                        Text("Enter 0 to 10,080 whole minutes. The workout will start that many minutes before you tapped Finish. Logged sets will stay unchanged.")
                    } else {
                        Text("Enter 0 to 10,080 whole minutes. Your start and finish times and logged sets will stay the same.")
                    }
                }
                .foregroundStyle(.themeDim)
            }
            Button("Save and finish") {
                guard let activeMs else { return }
                let correction = request
                if correction.finishingEarly {
                    model.correct(.finishAfterTimeCorrection(correction, activeMs: activeMs))
                } else {
                    model.save { tx, stamp in
                        try tx.finishWorkout(stamp, correcting: correction, activeMs: activeMs)
                    }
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
        }
        .keyboardDone()
        .modifier(SaveFailureAlert(inEditor: true))
    }
}
