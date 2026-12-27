import SwiftUI
import WorkoutDomain
import WorkoutStore
import WorkoutSync

extension TrainingModel {
    var canOpenBodyJournal: Bool {
        guard let store, let space else { return false }
        if store.isLocal { return space.owner == .anonymous && space.id == ShownSpace.local.id }
        guard let scope = store.scope else { return false }
        return ownerJournalScope == scope && scope.shown == space
    }

    func bodyJournal(_ action: BodyAction? = nil, reviewing journal: BodyJournal? = nil,
                     days: BodyDay) async throws -> BodyJournal {
        guard let store, let space, canOpenBodyJournal else { throw StoreError.wrongSpace }
        guard let action else {
            let read = try await store.command(in: space) { try $0.bodyJournal(carryingUndoFrom: journal) }
            guard self.store === store, self.space == space, canOpenBodyJournal else { throw StoreError.wrongSpace }
            return read
        }
        guard let journal, !saving else { throw BodyError.stale }
        saving = true
        defer { if self.store === store { saving = false } }
        let stamp = TrainingWrite(at: Self.now, ids: RandomIDs())
        #if DEBUG
        let fault = debug.bodyFault()
        #endif
        let (updated, fresh) = try await store.command(in: space) { tx in
            let updated = try tx.changeBody(action, reviewing: journal, days: days, stamp)
            #if DEBUG
            try fault.check()
            #endif
            return (updated, try tx.trainingSnapshot())
        }
        #if DEBUG
        await debug.afterReply(.body)
        #endif
        guard self.store === store, self.space == space, canOpenBodyJournal else { throw StoreError.wrongSpace }
        snapshot = fresh
        committed(to: store)
        return updated
    }
}

enum BodyText {
    static func number(_ value: Double) -> String {
        value.formatted(.number.grouping(.never).precision(.fractionLength(0...2)))
    }

    static func summary(_ row: RecordValue) -> String {
        let weight = row["weight"].number.map { "\(number($0)) \(row["unit"].text ?? "")" }
        let fat = row["bodyFat"].number.map { "\(number($0))%" }
        return [weight, fat].compactMap { $0 }.joined(separator: " · ")
    }

    static func date(_ date: Date, zone: TimeZone, year: Bool = false) -> String {
        var format = Date.FormatStyle().month(.abbreviated).day()
        if year { format = format.year() }
        format.timeZone = zone
        return date.formatted(format)
    }
}

struct BodyMeasurementsView: View {
    let revealNotice: () -> Void
    @Environment(TrainingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    @Environment(\.timeZone) private var zone
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.scenePhase) private var phase
    @State private var journal: BodyJournal?
    @State private var displayUnit: String?
    @State private var editor: Editor?
    @State private var loadFailed = false
    @State private var notice: String?
    @State private var retry: (action: BodyAction, review: BodyJournal)?
    @State private var undoUntil: ContinuousClock.Instant?
    @State private var expanded = false

    private struct Editor: Identifiable {
        let id = UUID()
        let date: Date
        let journal: BodyJournal
        let unit: String
        let zone: TimeZone
    }

    private var days: BodyDay { BodyDay(zone: zone) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Body weight").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("body.heading")
                Spacer()
                Button("Log", systemImage: "plus") {
                    if let journal {
                        open(Date(timeIntervalSince1970: Double(TrainingModel.now) / 1000), in: journal)
                    }
                }
                .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small, expand: false))
                .accessibilityLabel("Log weight").accessibilityIdentifier("body.log")
                .disabled(journal == nil || model.saving)
            }
            if let notice {
                WorkoutCard {
                    VStack {
                        Text(notice)
                        if let retry {
                            Button("Retry") { change(retry.action, retry.review) }
                                .buttonStyle(WorkoutButtonStyle(variant: .primary))
                        }
                        Button("Dismiss") { self.notice = nil; retry = nil }
                            .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                    }
                }
                .id("body.notice")
                .onAppear {
                    revealNotice()
                    UIAccessibility.post(notification: .announcement, argument: notice)
                }
            }
            if let journal {
                contents(journal)
            } else if loadFailed {
                Button("Retry loading body weight") { Task { await load() } }
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary))
            } else {
                ProgressView("Loading body weight")
            }
        }
        .foregroundStyle(theme.ink)
        .privacySensitive()
        .opacity(phase == .background ? 0 : 1)
        .task(id: model.historyRevision) { await load() }
        .task(id: undoUntil) {
            guard let deadline = undoUntil else { return }
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            if deadline == undoUntil { undoUntil = nil }
        }
        .sheet(item: $editor) { review in
            BodyEditor(journal: review.journal, date: review.date, unit: review.unit, days: BodyDay(zone: review.zone)) { action in
                let latest = try await model.bodyJournal(action, reviewing: review.journal, days: BodyDay(zone: review.zone))
                journal = latest
                undoUntil = nil
                editor = nil
            } stale: {
                editor = nil
                await load()
            }
            .interactiveDismissDisabled(model.saving)
        }
    }

    private func open(_ date: Date, in journal: BodyJournal) {
        notice = nil
        retry = nil
        editor = Editor(date: date, journal: journal, unit: displayUnit ?? journal.unit, zone: zone)
    }

    private func load() async {
        do {
            let fresh = try await model.bodyJournal(reviewing: undoUntil == nil ? nil : journal, days: days)
            try Task.checkCancellation()
            journal = fresh
            loadFailed = false
            if fresh.deletedDay == nil { undoUntil = nil }
        } catch {
            guard !Task.isCancelled else { return }
            journal = nil
            editor = nil
            retry = nil
            loadFailed = true
        }
    }

    private func change(_ action: BodyAction, _ review: BodyJournal) {
        Task {
            retry = nil
            notice = nil
            undoUntil = nil
            do {
                journal = try await model.bodyJournal(action, reviewing: review, days: days)
                undoUntil = journal?.deletedDay == nil ? nil : .now.advanced(by: .seconds(5))
            } catch StoreError.sqlite, is CocoaError {
                retry = (action, review)
                notice = "The change couldn’t be saved. Check available storage and try again."
            } catch {
                await load()
                notice = "The record changed. Review the latest entries."
            }
        }
    }

    @ViewBuilder private func contents(_ journal: BodyJournal) -> some View {
        let unit = displayUnit ?? journal.unit
        let trend = journal.trend(in: unit, days: days)
        if let deleted = journal.deletedDay, let undoUntil, undoUntil > .now {
            Button("Undo deletion · \(deleted)") {
                if undoUntil > .now { change(.undo, journal) }
            }
            .buttonStyle(WorkoutButtonStyle(variant: .primary))
            .accessibilityIdentifier("body.undo").id("body.notice")
            .onAppear {
                revealNotice()
                UIAccessibility.post(notification: .announcement, argument: "Entry deleted. Undo available.")
            }
        }
        if journal.entries.isEmpty {
            WorkoutCard {
                Text("Log weight to see your seven-day average. You can record body fat on its own, too.").foregroundStyle(theme.dim)
                    .accessibilityIdentifier("body.empty")
            }
        } else {
            BodyUnitPicker(unit: Binding(get: { unit }, set: { displayUnit = $0 }), label: "Display unit")
            stats(trend, unit)
            if trend.chartPoints.count > 1 {
                BodyTrendChart(points: trend.chartPoints, unit: unit)
            }
            Text("Recent entries").font(.headline).accessibilityAddTraits(.isHeader)
            WorkoutCard {
                VStack(spacing: 8) {
                    ForEach(journal.entries.reversed().prefix(expanded ? journal.entries.count : 7), id: \.id) { row in
                        entry(row, in: journal)
                    }
                }
            }
            if journal.entries.count > 7 {
                Button(expanded ? "Show recent entries" : "Show all \(journal.entries.count) entries") { expanded.toggle() }
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small))
                    .accessibilityIdentifier("body.expand")
            }
        }
        Text("Private on this iPhone. Full backups include these entries.")
            .font(.footnote).foregroundStyle(theme.dim)
    }

    private func stats(_ trend: BodyTrend, _ unit: String) -> some View {
        let last = trend.weighed.last
        let large = size >= .xxLarge
        let layout = large ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        let change = trend.change.map {
            ($0 > 0 ? "+" : $0 < 0 ? "−" : "±") + BodyText.number(abs($0)) + " in 30 days"
        }
        return layout {
            tile("Latest", last.map { BodyText.number($0.weight) + " " + unit },
                 last.map { BodyText.date($0.date, zone: zone) }, "latest")
            tile("7-day avg", last.map { BodyText.number($0.average) }, change, "average")
            tile("Body fat", trend.fat.map { BodyText.number($0.value) + "%" },
                 trend.fat.map { BodyText.date($0.date, zone: zone) }, "fat")
        }
    }

    private func tile(_ title: String, _ value: String?, _ sub: String?, _ key: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16)
        let layout = size >= .xxLarge && size < .accessibility3
            ? AnyLayout(HStackLayout()) : AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
        return layout {
            Text(title).font(.caption.bold()).foregroundStyle(theme.dim)
            Text(value ?? "—").font(.headline).monospacedDigit()
            if let sub { Text(sub).font(.caption).foregroundStyle(theme.ink) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10).background(theme.panel, in: shape).overlay(shape.strokeBorder(theme.line))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue([value ?? "No entry", sub].compactMap { $0 }.joined(separator: ", "))
        .accessibilityIdentifier("body." + key)
    }

    @ViewBuilder private func entry(_ row: RecordValue, in journal: BodyJournal) -> some View {
        let day = row["date"].text ?? ""
        let date = days.start(day)
        let title = date.map { BodyText.date($0, zone: zone, year: true) } ?? day
        HStack {
            Button {
                if let date { open(date, in: journal) }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.subheadline).foregroundStyle(theme.dim)
                    Text(BodyText.summary(row)).font(.body.bold()).monospacedDigit()
                }
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit \(title), \(BodyText.summary(row))")
            .accessibilityIdentifier("body.entry." + day)
            .disabled(model.saving || date == nil || row.id != RecordKey("w-" + day))
            Button("Delete \(title)", systemImage: "trash") { change(.delete(row.id), journal) }
                .labelStyle(.iconOnly).buttonStyle(WorkoutButtonStyle(variant: .ghost, size: .small, expand: false))
                .accessibilityIdentifier("body.delete." + day)
                .disabled(model.saving)
        }
    }
}
