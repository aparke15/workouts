import SwiftUI
import WorkoutDomain
import WorkoutStore

// Drafts live above the workout list. The list builds its rows lazily, so at
// the largest text sizes the pinned Log set can be on screen before the
// fields it saves.

@MainActor @Observable
final class SetDraft {
    var choice = SetChoice.planned
    var weight = ""
    var reps = ""
    var seconds: String?
    var timer = SetTimer()

    var edited: Bool {
        choice != .planned || !weight.isEmpty || !reps.isEmpty || seconds != nil || timer.running
    }
}

@MainActor @Observable
final class IntervalResultDraft {
    var delay: Int?
    var rounds: String?
    var reps: String?
    var seconds: String?
}

/// Keeps one draft while its set is showing. Any other set, or none, starts blank.
@MainActor
final class DraftKeeper<Draft: AnyObject> {
    private var key: [RecordValue]?
    private var draft: Draft?

    func draft(for key: [RecordValue], new: () -> Draft) -> Draft {
        if let draft, self.key == key { return draft }
        let made = new()
        (self.key, draft) = (key, made)
        return made
    }

    func clear() { (key, draft) = (nil, nil) }
}

/// The next set and its draft: what Log set would save now.
@MainActor
struct SetLog {
    let plan, exercise: RecordValue
    let target: WorkoutTarget
    let lastWeight: Double?
    let plannedType: String?
    let previous: Double?
    let draft: SetDraft

    var goal: RecordValue { Goals.effective(plan) }
    var weighted: Bool { exercise.phoneMetric == .weighted }
    var timed: Bool { exercise.phoneMetric == .time }
    var suggestion: Double? {
        previous.map {
            SetRules.dropWeight(from: $0, increment: exercise["progression"]["increment"].number ?? 0, unit: exercise.unit)
        }
    }
    var initialWeight: Double { suggestion ?? goal["weight"].number ?? lastWeight ?? 0 }
    var weight: Double? { draft.weight.isEmpty ? initialWeight : draft.weight.weight }
    var reps: Double? { draft.reps.isEmpty ? (goal["reps"].number ?? 0) : draft.reps.amount }
    var seconds: Double? { SetTimer.actual(draft: draft.seconds, goal: goal["time"].number) }

    var ready: Bool {
        if timed { return seconds != nil }
        guard let reps else { return false }
        return !weighted || (weight != nil && Int(exactly: reps) != nil)
    }

    func save(_ model: TrainingModel) {
        let id = plan.id, target = target, type = draft.choice
        if timed {
            guard let seconds else { return }
            model.save(logging: true) { tx, stamp in
                try tx.logSet(target: target, plan: id, seconds: seconds, type: type, stamp)
            }
            return
        }
        guard let reps else { return }
        if weighted {
            guard let weight, let count = Int(exactly: reps) else { return }
            model.save(logging: true) { tx, stamp in
                try tx.logSet(target: target, plan: id, weight: weight, reps: count, type: type, stamp)
            }
        } else {
            model.save(logging: true) { tx, stamp in
                try tx.logSet(target: target, plan: id, reps: reps, type: type, stamp)
            }
        }
    }
}

struct LogSetButton: View {
    @Environment(TrainingModel.self) private var model
    let log: SetLog

    var body: some View {
        Button("Log set") {
            if !log.timed {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
            log.save(model)
        }
        .buttonStyle(WorkoutButtonStyle(variant: .hit))
        .accessibilityIdentifier("workout.log")
        .disabled(!log.ready)
    }
}

/// The next interval set and its draft.
@MainActor
struct IntervalLog {
    let plan, exercise: RecordValue
    let target: WorkoutTarget
    let timer: IntervalTimer
    let saved: IntervalActual?
    let draft: IntervalResultDraft

    var initial: RecordValue { .object((saved ?? IntervalActual(defaults: timer)).fields) }

    var actual: IntervalActual? {
        func number(_ text: String?, _ key: String) -> Double? {
            SetTimer.actual(draft: text, goal: initial[key].number)
        }
        return IntervalActual(timer: timer, rounds: number(draft.rounds, "actualRounds"),
                              reps: number(draft.reps, "actualReps"), seconds: number(draft.seconds, "actualTime"))
    }
}

struct LogIntervalButton: View {
    @Environment(TrainingModel.self) private var model
    let log: IntervalLog
    var expand = false

    var body: some View {
        Button("Log set") {
            guard let actual = log.actual else { return }
            let id = log.plan.id, target = log.target
            model.save(logging: true) { tx, stamp in
                try tx.logSet(target: target, plan: id, interval: actual, stamp)
            }
        }
        .buttonStyle(WorkoutButtonStyle(variant: .primary, expand: expand))
        .disabled(log.actual == nil)
    }
}

/// Keeps Log set on screen when its place in the list is not.
///
/// Accessibility text sizes always pin it. Other sizes pin it once its row,
/// with the list at the top, ends below the screen: a small phone, landscape
/// or a day with much to say. It then stays pinned for the rest of the
/// workout, so it doesn't move from one set to the next. From iOS 26 on, any
/// size also pins it while a number is being edited, as the keyboard and its
/// Done button cover the row.
struct PinnedLog<Bar: View>: ViewModifier {
    /// The bottom of the Log set row on screen. Nil when there is nothing to log.
    let rowBottom: CGFloat?
    @Binding var overflows: Bool
    let pinned: Bool
    /// The height from the edited number down to the Log set row. Nil while Done isn't showing.
    let editing: CGFloat?
    @ViewBuilder let bar: () -> Bar
    @Environment(\.workoutTheme) private var theme
    @State private var atTop = true
    @State private var screenBottom: CGFloat?
    @State private var room: CGFloat = .infinity
    @State private var barHeight: CGFloat = 0
    /// A number with its title.
    @ScaledMetric private var number: CGFloat = 110

    private struct Fit: Equatable {
        let row, screen: CGFloat?
        let atTop, editing: Bool
    }

    /// Landscape with the keyboard open leaves too little for the bar and the
    /// field being typed in. Done brings the bar back.
    private var hasRoom: Bool { room >= 220 }

    /// While a number is edited, the page ends this far above the bar. The bar then covers its own row,
    /// and the numbers in between stay in reach: after the weight come the reps. If they don't fit,
    /// only the edited number does.
    private var gap: CGFloat {
        guard let editing else { return 0 }
        return room - barHeight - editing < number ? KeyboardDone.room : editing
    }

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { abs($0.contentOffset.y + $0.contentInsets.top) <= 1 }
                action: { atTop = $1 }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                BottomBarSlot {
                    if pinned, hasRoom {
                        bar()
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity)
                            .background(theme.base)
                            .overlay(alignment: .top) { theme.line.frame(height: 1) }
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 }
                            .padding(.top, gap)
                    }
                }
            }
            .preference(key: BottomBarHeight.self, value: pinned && hasRoom ? barHeight : 0)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room = $0 }
            .background {
                Color.clear
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { screenBottom = $0 }
                    .ignoresSafeArea(.keyboard)
            }
            .task(id: Fit(row: rowBottom, screen: screenBottom, atTop: atTop, editing: editing != nil)) {
                // Let the row, the screen and the scroll position settle together.
                await Task.yield()
                guard !Task.isCancelled, atTop, editing == nil, let rowBottom, let screenBottom else { return }
                if rowBottom > screenBottom + 0.5 { overflows = true }
            }
    }
}
