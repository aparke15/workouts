import SwiftUI
import WorkoutDomain

/// Plot sessions at their actual dates, with room for one point or a flat
/// run. Session buttons can still reach every entry sharing the same date.
private struct ExerciseLine {
    let points: [ExercisePoint]
    let scale: ExerciseScale

    init(_ points: [ExercisePoint]) {
        self.points = points
        let values = points.map(\.value)
        scale = ExerciseScale(low: values.min() ?? 0, high: values.max() ?? 0)
    }

    func x(_ point: ExercisePoint, width: CGFloat) -> CGFloat {
        guard let a = points.first?.session.date, let b = points.last?.session.date, b > a else { return width / 2 }
        return width * ((point.session.date - a) / (b - a))
    }

    func position(_ point: ExercisePoint, size: CGSize) -> CGPoint {
        CGPoint(x: x(point, width: size.width), y: size.height * scale.position(point.value))
    }

    func nearest(to x: CGFloat, width: CGFloat) -> ExercisePoint? {
        points.min { abs(self.x($0, width: width) - x) < abs(self.x($1, width: width) - x) }
    }

    func draw(_ context: inout GraphicsContext, size bounds: CGSize, theme: WorkoutTheme,
              selected: ExercisePoint?, small: Bool) {
        // Keep the endpoint markers inside the canvas, including at the scale limits.
        let inset: CGFloat = small ? 4 : 8
        let size = CGSize(width: bounds.width - 2 * inset, height: bounds.height - 2 * inset)
        context.translateBy(x: inset, y: inset)
        guard size.width > 0, size.height > 0, let first = points.first, let last = points.last else { return }
        if !small {
            for tick in scale.ticks {
                let y = size.height * scale.position(tick)
                var grid = Path()
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(grid, with: .color(theme.line), lineWidth: 1)
            }
        }
        var line = Path()
        line.addLines(points.map { position($0, size: size) })
        var area = line
        area.addLine(to: CGPoint(x: x(last, width: size.width), y: size.height))
        area.addLine(to: CGPoint(x: x(first, width: size.width), y: size.height))
        area.closeSubpath()
        context.fill(area, with: .color(theme.hit.opacity(0.12)))
        context.stroke(line, with: .color(theme.hit), style: StrokeStyle(lineWidth: small ? 2 : 2.5, lineJoin: .round))
        let focus = position(selected ?? last, size: size)
        if !small {
            var guide = Path()
            guide.move(to: CGPoint(x: focus.x, y: 0))
            guide.addLine(to: CGPoint(x: focus.x, y: size.height))
            context.stroke(guide, with: .color(theme.dim), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            if points.count <= 24 {
                for point in points {
                    let p = position(point, size: size)
                    context.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(theme.hit))
                }
            }
        }
        let r: CGFloat = small ? 3 : 6
        let circle = Path(ellipseIn: CGRect(x: focus.x - r, y: focus.y - r, width: 2 * r, height: 2 * r))
        context.fill(circle, with: .color(theme.hit))
        if !small { context.stroke(circle, with: .color(theme.ink), lineWidth: 2) }
    }
}

struct ExerciseSparkline: View {
    let points: [ExercisePoint]
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        if points.count > 1 {
            let line = ExerciseLine(points)
            Canvas { context, size in
                line.draw(&context, size: size, theme: theme, selected: nil, small: true)
            }
            .frame(width: 72, height: 44)
        }
    }
}

struct ExerciseTrendChart: View {
    let history: RepsHistory
    @Environment(\.workoutTheme) private var theme
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.timeZone) private var zone
    @State private var measure: ExerciseMeasure?
    @State private var selected: RecordKey?

    var body: some View {
        let choices = history.measures
        let current = measure.flatMap { choices.contains($0) ? $0 : nil } ?? choices.first
        WorkoutCard {
            VStack(alignment: .leading, spacing: 12) {
                if let current {
                    if choices.count > 1 { selector(choices, current: current) }
                    else { Text(current.label).font(.headline) }
                    graph(current)
                    if current == .estimatedMax {
                        Text("Estimated from sets of 1–12 reps using the Epley formula.")
                            .font(.footnote).foregroundStyle(theme.dim)
                    }
                } else {
                    Label("No chart yet", systemImage: "chart.xyaxis.line").font(.headline)
                    Text("Warm-ups are listed in sessions. Only work sets with a result count toward records.")
                        .font(.subheadline).foregroundStyle(theme.dim)
                }
            }
        }
    }

    private func selector(_ choices: [ExerciseMeasure], current: ExerciseMeasure) -> some View {
        let columns = size >= .accessibility2 ? 1 : size >= .xxLarge || choices.count > 3 ? 2 : choices.count
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
            ForEach(choices, id: \.self) { choice in
                Button(choice.label) { measure = choice }
                    .buttonStyle(WorkoutButtonStyle(variant: choice == current ? .primary : .secondary, size: .small))
                    .accessibilityAddTraits(choice == current ? .isSelected : [])
                    .accessibilityIdentifier("history.measure.\(choice.rawValue)")
            }
        }
    }

    @ViewBuilder
    private func graph(_ current: ExerciseMeasure) -> some View {
        let points = history.points(current)
        if let first = points.first, let last = points.last {
            let index = points.firstIndex { $0.id == selected } ?? points.count - 1
            let point = points[index]
            let date = HistoryText.date(point.session.date, zone: zone)
            let value = HistoryText.value(point, unit: history.unit)
            let origin = "\(point.session.program) · Week \(point.session.week)"
            let line = ExerciseLine(points)
            HStack(spacing: 8) {
                step(-1, index: index, points: points)
                VStack(spacing: 4) {
                    Text(value).font(.title3.bold()).monospacedDigit()
                        .accessibilityIdentifier("history.value")
                    Text(date).font(.subheadline).accessibilityIdentifier("history.date")
                    Text(origin).font(.caption).foregroundStyle(theme.dim)
                        .accessibilityIdentifier("history.origin")
                }.fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity).multilineTextAlignment(.center)
                step(1, index: index, points: points)
            }
            VStack(spacing: 6) {
                HStack(spacing: 4) {
                    axis(line.scale)
                    GeometryReader { proxy in
                        let width = max(0, proxy.size.width - 16)
                        Canvas { context, area in
                            line.draw(&context, size: area, theme: theme, selected: point, small: false)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { tap in selected = line.nearest(to: tap.x - 8, width: width)?.id }
                        .gesture(SidewaysDrag { x, _ in selected = line.nearest(to: x - 8, width: width)?.id })
                    }
                }
                .frame(height: size.isAccessibilitySize ? 100 : 144)
                HStack {
                    Text(HistoryText.date(first.session.date, zone: zone, year: false))
                    if last.session.date != first.session.date {
                        Spacer()
                        Text(HistoryText.date(last.session.date, zone: zone, year: false))
                    }
                }
                .font(.caption).foregroundStyle(theme.dim)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("history.chart")
            .accessibilityLabel("\(history.name), \(current.label) per session")
            .accessibilityValue("\(index + 1) of \(points.count), \(date), \(value), \(origin)")
            .accessibilityAdjustableAction { direction in
                let target = index + (direction == .increment ? 1 : -1)
                if points.indices.contains(target) { selected = points[target].id }
            }
        }
    }

    private func axis(_ scale: ExerciseScale) -> some View {
        let ticks = size.isAccessibilitySize ? [scale.lower, scale.upper] : scale.ticks
        return VStack(alignment: .trailing, spacing: 0) {
            ForEach(ticks.indices.reversed(), id: \.self) { i in
                Text(ticks[i].formatted(.number.notation(.compactName).precision(.significantDigits(1...5))))
                if i != 0 { Spacer(minLength: 0) }
            }
        }
        .font(.caption).monospacedDigit().foregroundStyle(theme.dim)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func step(_ delta: Int, index: Int, points: [ExercisePoint]) -> some View {
        let target = index + delta
        return Button(delta < 0 ? "Earlier session" : "Later session", systemImage: delta < 0 ? "chevron.left" : "chevron.right") {
            if points.indices.contains(target) { selected = points[target].id }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small, expand: false))
        .disabled(!points.indices.contains(target))
        .accessibilityIdentifier(delta < 0 ? "history.earlier" : "history.later")
    }
}
