import SwiftUI
import WorkoutDomain

struct BodyTrendChart: View {
    let points: [BodyTrend.Point]
    let unit: String
    @Environment(\.workoutTheme) private var theme
    @Environment(\.timeZone) private var zone
    @Environment(\.dynamicTypeSize) private var size
    @State private var selected: String?

    var body: some View {
        if let first = points.first, let last = points.last {
            let index = points.lastIndex { $0.day == selected } ?? (points.count - 1)
            let point = points[index]
            let value = "\(BodyText.date(point.date, zone: zone, year: true)) · \(BodyText.number(point.average)) \(unit) average"
            WorkoutCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("7-day average").font(.headline)
                    plot(first, last, index: index)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Weight trend, seven-day average")
                        .accessibilityValue(value)
                        .accessibilityIdentifier("body.trend")
                        .accessibilityAdjustableAction { direction in
                            let target = index + (direction == .increment ? 1 : -1)
                            if points.indices.contains(target) { selected = points[target].day }
                        }
                    HStack {
                        Text(BodyText.date(first.date, zone: zone))
                        Spacer()
                        Text(BodyText.date(last.date, zone: zone))
                    }
                    .font(.caption).foregroundStyle(theme.dim)
                    HStack {
                        step(-1, index: index)
                        Text(value).font(.subheadline).monospacedDigit().multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("body.readout")
                        step(1, index: index)
                    }
                }
            }
        }
    }

    private func step(_ delta: Int, index: Int) -> some View {
        let target = index + delta
        return Button(delta < 0 ? "Earlier weigh-in" : "Later weigh-in", systemImage: delta < 0 ? "chevron.left" : "chevron.right") {
            if points.indices.contains(target) { selected = points[target].day }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small, expand: false))
        .disabled(!points.indices.contains(target))
        .accessibilityIdentifier(delta < 0 ? "body.earlier" : "body.later")
    }

    private func plot(_ first: BodyTrend.Point, _ last: BodyTrend.Point, index: Int) -> some View {
        let low = points.map(\.average).min() ?? 0
        let high = points.map(\.average).max() ?? 0
        let span = max(1, last.date.timeIntervalSince(first.date))
        return GeometryReader { geometry in
            let coords = points.map { point in
                CGPoint(x: 7 + max(0, geometry.size.width - 14) * point.date.timeIntervalSince(first.date) / span,
                        y: 7 + (geometry.size.height - 14) * (high == low ? 0.5 : (high - point.average) / (high - low)))
            }
            Canvas { context, size in
                var path = Path()
                path.addLines(coords)
                context.stroke(path, with: .color(theme.hit), lineWidth: 3)
                for (i, position) in coords.enumerated() {
                    let r: CGFloat = i == index ? 6 : 3
                    let dot = CGRect(x: position.x - r, y: position.y - r, width: r * 2, height: r * 2)
                    context.fill(Path(ellipseIn: dot), with: .color(i == index ? theme.ink : theme.hit))
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { tap in
                if let i = coords.indices.min(by: { abs(coords[$0].x - tap.x) < abs(coords[$1].x - tap.x) }) {
                    selected = points[i].day
                }
            }
        }
        .frame(height: size.isAccessibilitySize ? 58 : 108)
    }
}
