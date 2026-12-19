import SwiftUI
import WorkoutDomain

struct MuscleMapView: View {
    let history: MuscleHistory
    let showHistory: () -> Void
    @Environment(\.workoutTheme) private var theme
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.calendar) private var calendar
    @State private var now = instant()
    @State private var back = 0
    @State private var picked: String?
    private var start: Date { history.start(at: now, back: back) }
    private var week: MuscleHistory.Week { history[start] }
    private var when: String {
        if back < 2 { return back == 0 ? "this week" : "last week" }
        var format = Date.FormatStyle().month(.abbreviated).day().year()
        format.timeZone = calendar.timeZone
        return "week of " + start.formatted(format)
    }

    private static func instant() -> Date { Date(timeIntervalSince1970: Double(TrainingModel.now) / 1000) }

    private func refresh() { updateDay(Self.instant()) }

    private func updateDay(_ current: Date) {
        if history.start(at: current, back: back) != start { picked = nil }
        now = current
    }

    private func last(_ muscle: String) -> String? {
        back == 0 ? history.lastTrained(muscle, now: now) : nil
    }

    private func detail(_ muscle: String?) -> String {
        guard let muscle else { return week.headline(when: when) }
        let row = week[muscle]
        return [muscle.capitalized, row.setsText, last(muscle), row.exercises.joined(separator: ", ")]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func toggle(_ muscle: String?) {
        picked = muscle == picked ? nil : muscle
        UIAccessibility.post(notification: .announcement, argument: detail(picked))
    }

    var body: some View {
        let trained = week.ranked
        let top = trained.first.map { week[$0].sets } ?? 0
        let none = MuscleArt.shared.groups.filter { week[$0].sets == 0 }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Muscles").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                #if DEBUG
                if TrainingModel.testing && ProcessInfo.processInfo.arguments.contains("-advanceMuscleDay") {
                    Button("Next day") { updateDay(calendar.date(byAdding: .day, value: 1, to: now) ?? now) }
                }
                #endif
                Button("Exercise history", systemImage: "clock.arrow.circlepath", action: showHistory)
                    .labelStyle(.iconOnly).buttonStyle(WorkoutButtonStyle(variant: .ghost, size: .small, expand: false))
                    .accessibilityIdentifier("muscles.history")
            }
            HStack {
                step(earlier: true)
                Text(when.capitalized).font(.headline).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity).accessibilityIdentifier("muscles.week")
                step(earlier: false)
            }
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                count("Muscle", trained.count)
                count("Set", week.sets)
                count("Exercise", week.exercises)
            }
            WorkoutCard {
                VStack(spacing: 12) {
                    Text(detail(picked)).font(.subheadline.bold()).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity)
                        .accessibilityIdentifier("muscles.readout")
                    HStack(alignment: .top, spacing: 8) {
                        figure(front: true)
                        figure(front: false)
                    }.frame(maxWidth: 360)
                    legend
                    Text("Tap a muscle or choose one below.").font(.subheadline).foregroundStyle(theme.dim)
                        .multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity)
            }
            ForEach(trained, id: \.self) { muscle in
                choice(muscle, top: top)
            }
            if !none.isEmpty {
                Text("No sets").font(.headline).accessibilityAddTraits(.isHeader)
                let columns = size.isAccessibilitySize ? 1 : 2
                Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                    ForEach(Array(stride(from: 0, to: none.count, by: columns)), id: \.self) { i in
                        GridRow {
                            ForEach(none[i..<min(i + columns, none.count)], id: \.self) { choice($0, top: 0) }
                        }
                    }
                }
            }
            if week.unknown > 0 {
                Text("Unclassified · \(week.unknown) \(week.unknown == 1 ? "set" : "sets") · \(week.unknownNames.joined(separator: ", "))")
                    .accessibilityIdentifier("muscles.unknown")
            }
            Text("Each main muscle earns one set. Helping muscles earn half a set. Warm-ups and stretches don’t count. Cardio counts only for the muscles it works.")
                .font(.footnote).foregroundStyle(theme.dim)
        }
        .foregroundStyle(theme.ink)
        .onAppear(perform: refresh)
        .onChange(of: phase) { if phase == .active { refresh() } }
        .onChange(of: start) { picked = nil }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in refresh() }
    }

    private func step(earlier: Bool) -> some View {
        let enabled = earlier ? back < MuscleHistory.weekCount - 1 : back > 0
        return Button(earlier ? "Earlier week" : "Later week", systemImage: earlier ? "chevron.left" : "chevron.right") {
            picked = nil
            back += earlier ? 1 : -1
        }
        .labelStyle(.iconOnly)
        .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small, expand: false))
        .disabled(!enabled)
        .accessibilityIdentifier(earlier ? "muscles.earlier" : "muscles.later")
    }

    private func count(_ label: String, _ n: Int) -> some View {
        let layout = size.isAccessibilitySize ? AnyLayout(HStackLayout()) : AnyLayout(VStackLayout(spacing: 2))
        return layout {
            Text(String(n)).font(.title2.bold()).monospacedDigit()
            Text(n == 1 ? label : label + "s").font(.subheadline).foregroundStyle(theme.dim)
        }
        .frame(maxWidth: .infinity, alignment: size.isAccessibilitySize ? .leading : .center)
        .accessibilityElement(children: .combine)
    }

    private func choice(_ muscle: String, top: Double) -> some View {
        let row = week[muscle]
        let selected = picked == muscle
        var description = [row.setsText]
        if let when = last(muscle) { description.append("Last trained " + when) }
        description += row.exercises
        return Button {
            toggle(muscle)
        } label: {
            HStack {
                if top > 0 && !size.isAccessibilitySize { closeUp(muscle).padding(.leading, 10) }
                choiceLabel(muscle, row: row, selected: selected, top: top)
            }
            .background(theme.panel, in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? theme.ink : theme.line, lineWidth: selected ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(muscle.capitalized)
        .accessibilityValue(description.joined(separator: ", "))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("muscles.group." + muscle.replacingOccurrences(of: " ", with: "-"))
    }

    private func choiceLabel(_ muscle: String, row: MuscleHistory.Row, selected: Bool, top: Double) -> some View {
        var details = top > 0 ? [row.setsText] : []
        if let when = last(muscle) { details.append(when) }
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(muscle.capitalized).font(.headline)
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark.circle.fill") }
            }
            if top > 0 {
                GeometryReader { proxy in
                    Capsule().fill(theme.raised).overlay(alignment: .leading) {
                        Capsule().fill(theme.hit).frame(width: proxy.size.width * max(0.04, row.sets / top))
                    }
                }.frame(height: 5)
                Text(row.exercises.joined(separator: ", ")).font(.subheadline)
            }
            if top > 0 || back == 0 {
                Text(details.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(theme.dim)
            }
        }
        .padding(12).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
    }

    private var legend: some View {
        let labels = ["0", "½–3½", "4–9½", "10+"]
        let descriptions = ["Zero sets", "Half to three and a half sets", "Four to nine and a half sets", "Ten or more sets"]
        let columns = size >= .xxLarge ? 2 : 4
        return VStack(spacing: 8) {
            ForEach(Array(stride(from: 0, to: labels.count, by: columns)), id: \.self) { first in
                HStack(spacing: 8) {
                    ForEach(first..<(first + columns), id: \.self) { i in
                        VStack {
                            Capsule().fill(theme.raised).overlay(Capsule().fill(shade(i)))
                                .overlay(Capsule().strokeBorder(theme.dim.opacity(i == 0 ? 0.5 : 0)))
                                .frame(height: 8)
                            Text(labels[i]).font(.subheadline.bold()).fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(descriptions[i])
                    }
                }
            }
        }
    }

    private func shade(_ band: Int) -> Color { theme.hit.opacity([0, 0.35, 0.65, 1][band]) }

    // These square crops follow MuscleCloseUp in BodyMap.tsx. A thumbnail
    // identifies a muscle, so always show it at full strength.
    private func closeUp(_ muscle: String) -> some View {
        let crop: (front: Bool, x: CGFloat, y: CGFloat, width: CGFloat) = switch muscle {
        case "chest", "front delts", "side delts", "biceps": (true, 18, 22, 64)
        case "forearms": (true, 54, 64, 44)
        case "abs", "obliques", "lower back": (muscle != "lower back", 20, 49, 60)
        case "glutes", "abductors": (false, 26, 82, 48)
        case "quads", "adductors": (true, 25, 97, 50)
        case "hamstrings": (false, 25, 106, 50)
        case "calves": (false, 24, 144, 52)
        default: (false, 18, 22, 64)
        }
        return Canvas { context, size in
            let scale = size.width / crop.width
            context.translateBy(x: -crop.x * scale, y: -crop.y * scale)
            for region in MuscleArt.shared.regions(front: crop.front, width: 100 * scale) {
                let path = Path(region.path)
                context.fill(path, with: .color(region.muscle == muscle ? theme.hit : theme.raised))
                context.stroke(path, with: .color(theme.dim.opacity(0.5)), lineWidth: 0.5)
            }
        }.frame(width: 56, height: 56).clipShape(.rect(cornerRadius: 12)).accessibilityHidden(true)
    }

    private func figure(front: Bool) -> some View {
        let name = front ? "Front" : "Back"
        let stats = week.ranked.prefix(3).map { "\($0) \(week[$0].setsText)" }.joined(separator: ", ")
        let summary = stats.isEmpty ? "No muscle has sets." : "Most sets: " + stats + "."
        return VStack {
            GeometryReader { proxy in
                Canvas { context, size in
                    let regions = MuscleArt.shared.regions(front: front, width: size.width)
                    for region in regions {
                        let band = region.muscle.map { week[$0].band } ?? 0
                        let path = Path(region.path)
                        context.fill(path, with: .color(theme.raised))
                        context.fill(path, with: .color(shade(band)))
                        context.stroke(path, with: .color(band == 0 ? theme.dim.opacity(0.5) : theme.panel))
                    }
                    if let picked {
                        for region in regions where region.muscle == picked {
                            context.stroke(Path(region.path), with: .color(theme.panel), lineWidth: 4)
                            context.stroke(Path(region.path), with: .color(theme.ink), lineWidth: 2)
                        }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { point in toggle(MuscleArt.shared.pick(point, front: front, width: proxy.size.width)) }
            }
            .aspectRatio(0.5, contentMode: .fit)
            .accessibilityElement(children: .ignore).accessibilityAddTraits(.isImage)
            .accessibilityLabel("\(name) body map. \(summary) Select any muscle in the list below.")
            .accessibilityIdentifier(front ? "muscles.front" : "muscles.back")
            Text(name).font(.subheadline).foregroundStyle(theme.dim)
        }
    }
}
