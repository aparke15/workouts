import SwiftUI
import WorkoutDomain
import WorkoutStore

/// Keep one local clock for the chart, muscle weeks and last-trained labels.
struct ProgressOverview: View {
    let history: WorkoutHistory
    let showHistory: () -> Void
    @Environment(\.workoutTheme) private var theme
    @Environment(\.scenePhase) private var phase
    @Environment(\.calendar) private var calendar
    @State private var now = instant()

    private static func instant() -> Date { Date(timeIntervalSince1970: Double(TrainingModel.now) / 1000) }

    var body: some View {
        let summary = history.weekly.summary(at: now)
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(summary.streak == 0 ? "No streak yet" :
                        "\(summary.streak) week\(summary.streak == 1 ? "" : "s") in a row", systemImage: "flame.fill")
                    .font(.headline).foregroundStyle(summary.streak == 0 ? theme.dim : theme.hitText)
                    .accessibilityIdentifier("weekly.streak")
                Spacer()
                Button("Exercise history", systemImage: "clock.arrow.circlepath", action: showHistory)
                    .labelStyle(.iconOnly).buttonStyle(WorkoutButtonStyle(variant: .ghost, size: .small, expand: false))
                    .accessibilityIdentifier("muscles.history")
            }
            WeeklyProgressView(weeks: summary.weeks)
            #if DEBUG
            if TrainingModel.testing && ProcessInfo.processInfo.arguments.contains("-advanceMuscleDay") {
                Button("Next day") { now = calendar.date(byAdding: .day, value: 1, to: now) ?? now }
            }
            #endif
            MuscleMapView(history: history.muscles, now: now)
        }
        .foregroundStyle(theme.ink)
        .onAppear { now = Self.instant() }
        .onChange(of: phase) { if phase == .active { now = Self.instant() } }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in now = Self.instant() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in now = Self.instant() }
    }
}

private struct WeeklyProgressView: View {
    typealias Week = WeeklyProgress.Week
    enum Measure: String, CaseIterable {
        case workouts, sets, time

        func value(_ week: Week) -> Int {
            switch self {
            case .workouts: week.workouts
            case .sets: week.sets
            case .time: week.minutes
            }
        }

        func display(_ week: Week) -> String { self == .time ? week.duration : String(value(week)) }
    }

    let weeks: [Week]
    @Environment(\.workoutTheme) private var theme
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var size
    @State private var measure = Measure.workouts
    @State private var back = 0
    private var index: Int { weeks.count - 1 - back }
    private var selected: Week { weeks[index] }
    private var large: Bool { size >= .xxLarge }

    private func date(_ week: Week) -> String {
        var format = Date.FormatStyle().month(.abbreviated).day()
        format.timeZone = calendar.timeZone
        return week.start.formatted(format)
    }

    var body: some View {
        let layout = large ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        if let current = weeks.last {
            layout {
                ForEach(Measure.allCases, id: \.self) { item in
                    tile(item, week: current)
                }
            }
            WorkoutCard {
                VStack(alignment: .leading, spacing: large ? 8 : 12) {
                    Text("Last 12 weeks").font(.subheadline.bold()).foregroundStyle(theme.dim)
                        .textCase(.uppercase).accessibilityAddTraits(.isHeader)
                    // Retain the same controls while Dynamic Type changes.
                    let options = size >= .accessibility2
                        ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
                    options { measures }
                    HStack {
                        step(1)
                        Text("Week of \(date(selected))").font(.headline)
                            .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                            .accessibilityIdentifier("weekly.date")
                        step(-1)
                    }
                    Text(selected.totals).font(.subheadline).foregroundStyle(theme.dim)
                        .frame(maxWidth: .infinity).multilineTextAlignment(.center)
                        .accessibilityIdentifier("weekly.totals")
                    chart
                }
            }
            .onChange(of: current.start) { back = 0 }
        }
    }

    private func tile(_ item: Measure, week: Week) -> some View {
        let layout = large && size < .accessibility3
            ? AnyLayout(HStackLayout()) : AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
        let shape = RoundedRectangle(cornerRadius: 16)
        return layout {
            Text(item.rawValue.capitalized).font(.caption.bold()).textCase(.uppercase).foregroundStyle(theme.dim)
            Text(item.display(week)).font(.title2.bold()).monospacedDigit()
            Text("This week").font(.caption).foregroundStyle(theme.dim)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, large ? 8 : 12)
        .background(theme.panel, in: shape).overlay(shape.strokeBorder(theme.line))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.rawValue.capitalized) this week")
        .accessibilityValue(item.display(week))
        .accessibilityIdentifier("weekly.tile.\(item.rawValue)")
    }

    private var measures: some View {
        ForEach(Measure.allCases, id: \.self) { item in
            Button(item.rawValue.capitalized) { measure = item }
                .buttonStyle(WorkoutButtonStyle(variant: measure == item ? .primary : .secondary, size: .small))
                .fixedSize(horizontal: large && size < .accessibility2 && item == .workouts, vertical: true)
                .accessibilityAddTraits(measure == item ? .isSelected : [])
                .accessibilityIdentifier("weekly.measure.\(item.rawValue)")
        }
    }

    private func move(_ offset: Int) {
        back = min(weeks.count - 1, max(0, back + offset))
    }

    private func step(_ direction: Int) -> some View {
        Button(direction > 0 ? "Previous chart week" : "Next chart week",
               systemImage: direction > 0 ? "chevron.left" : "chevron.right") { move(direction) }
            .labelStyle(.iconOnly)
            .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small, expand: false))
            .disabled(!weeks.indices.contains(index - direction))
            .accessibilityIdentifier(direction > 0 ? "weekly.earlier" : "weekly.later")
    }

    private var chart: some View {
        let maximum = max(1, weeks.map(measure.value).max() ?? 0)
        let empty = weeks.allSatisfy { $0.workouts == 0 && $0.sets == 0 }
        return VStack(spacing: 5) {
            GeometryReader { proxy in
                let width = proxy.size.width / CGFloat(weeks.count)
                let height = proxy.size.height - (large ? 0 : 22)
                ZStack(alignment: .bottomLeading) {
                    Rectangle().fill(theme.line).frame(height: 1)
                    ForEach(weeks.indices, id: \.self) { i in
                        let value = measure.value(weeks[i])
                        let h = height * CGFloat(value) / CGFloat(maximum)
                        let w = min(24, max(2, width - 3))
                        if i == index, back == 0, value > 0, !large {
                            // The full value remains in the summary. Never borrow
                            // space from a taller bar in the preceding column.
                            ViewThatFits {
                                Text(measure.display(selected)).font(.caption.bold())
                                    .fixedSize()
                                Color.clear.frame(width: 0, height: 0)
                            }
                                .frame(width: width, height: 18, alignment: .bottomTrailing)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .offset(y: -h - 4)
                        }
                        UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4)
                            .fill(index == i ? theme.hit : theme.dim)
                            .frame(width: w, height: max(h, index == i ? 3 : 0))
                            .offset(x: width * (CGFloat(i) + 0.5) - w / 2)
                        if index == i {
                            // The chosen week is marked by shape as well. A custom accent
                            // can equal the color of the other bars, and a week with no
                            // training has almost no bar to color.
                            Capsule().fill(theme.ink)
                                .frame(width: w + 4, height: 3)
                                .offset(x: width * (CGFloat(i) + 0.5) - (w + 4) / 2, y: 5)
                        }
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottomLeading)
                .contentShape(Rectangle())
                .onTapGesture { point in pick(point.x, width: width) }
                .gesture(SidewaysDrag { x, _ in pick(x, width: width) })
            }
            .frame(height: size >= .accessibility3 ? 190 : large ? 106 : 130)
            .overlay {
                if empty {
                    Text("No training in the last 12 weeks")
                        .font(.subheadline).foregroundStyle(theme.dim).multilineTextAlignment(.center)
                        .allowsHitTesting(false)
                }
            }
            HStack {
                Text(date(weeks[0]))
                Spacer()
                if !large { Text(date(weeks[5])); Spacer() }
                Text(date(weeks[weeks.count - 1]))
            }
            .font(.caption).foregroundStyle(theme.dim)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(measure.rawValue.capitalized) per week, last 12 weeks")
        .accessibilityValue((empty ? "No training in the last 12 weeks. " : "") + "Week of \(date(selected)), \(selected.totals)")
        .accessibilityAdjustableAction { direction in
            move(direction == .increment ? -1 : 1)
        }
        .accessibilityIdentifier("weekly.chart")
    }

    private func pick(_ x: CGFloat, width: CGFloat) {
        guard width > 0 else { return }
        back = weeks.count - 1 - min(weeks.count - 1, max(0, Int(x / width)))
    }
}

/// A sideways drag over a chart, or one that turns the 3D figure.
///
/// Reject vertical pans before recognition so the surrounding scroll view
/// can always reach the map, including a swipe that starts inside a bar.
struct SidewaysDrag: UIGestureRecognizerRepresentable {
    /// Where the finger is, and how far it went since the last call.
    let moved: (_ x: CGFloat, _ distance: CGFloat) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        guard pan.state == .began || pan.state == .changed || pan.state == .ended else { return }
        moved(context.converter.localLocation.x, pan.translation(in: pan.view).x)
        pan.setTranslation(.zero, in: pan.view)
    }
}
