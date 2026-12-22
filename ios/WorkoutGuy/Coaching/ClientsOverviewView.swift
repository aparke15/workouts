import SwiftUI
import WorkoutDomain
import WorkoutSync

/// Trainer: every client at a glance (web ClientsOverview). Read from the
/// server each time and kept in memory only.
struct ClientsOverviewView: View {
    @Environment(CoachingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    @State private var assigning = false

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Clients").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if model.loadingCards { ProgressView().accessibilityLabel("loading clients") }
            }
            Picker("Order", selection: $model.order) {
                ForEach(CoachingModel.CardOrder.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("clients.order")
            if let shown = model.state?.shown,
               CoachingPolicy.mayAssign(from: shown, accountType: model.state?.accountType) {
                Button("Assign a program", systemImage: "arrow.right.doc.on.clipboard") { assigning = true }
                    .buttonStyle(WorkoutButtonStyle(variant: .primary))
                    .accessibilityIdentifier("clients.assign")
            }
            if model.cards.isEmpty && !model.loadingCards {
                Text("No clients yet. Add one below and send them the invite code.")
                    .foregroundStyle(theme.dim)
                    .accessibilityIdentifier("clients.empty")
            }
            ForEach(model.sortedCards) { card in
                ClientCardView(card: card)
            }
        }
        .task(id: model.state?.epoch) { await model.loadOverview() }
        .sheet(isPresented: $assigning) { AssignProgramView() }
    }
}

struct ClientCardView: View {
    let card: ClientCard
    @Environment(CoachingModel.self) private var model
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        WorkoutCard {
            VStack(alignment: .leading, spacing: 8) {
                Text(card.space.name).font(.headline).accessibilityAddTraits(.isHeader)
                if card.space.awaitingClient {
                    InviteCodeView(space: card.space)
                } else if let summary = card.summary {
                    summaryView(summary)
                } else {
                    Label("Couldn’t load \(card.space.name)’s training.", systemImage: "wifi.exclamationmark")
                        .foregroundStyle(theme.dim)
                }
                checkIn
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("client.\(card.id)")
    }

    @ViewBuilder
    private func summaryView(_ summary: ClientSummary) -> some View {
        ForEach(summary.flags, id: \.text) { flag in
            Label(flag.text, systemImage: "exclamationmark.circle")
                .foregroundStyle(theme.missText)
                .fixedSize(horizontal: false, vertical: true)
        }
        if !summary.active.isEmpty {
            Text(summary.active.map(\.name).joined(separator: " · ")).foregroundStyle(theme.dim)
        }
        WeekBars(weeks: summary.weeks)
        HStack(spacing: 12) {
            if let last = summary.lastTrained {
                Text("trained \(model.since(last))")
            } else {
                Text("not trained yet")
            }
            if let week = summary.lastWeek {
                Text("last week \(week.done)/\(week.planned)")
                    .accessibilityLabel("last week \(week.done) of \(week.planned) planned days")
            }
        }
        .font(.footnote)
        .foregroundStyle(theme.dim)
    }

    @ViewBuilder
    private var checkIn: some View {
        switch card.checkIn {
        case .reading(let reading)?:
            VStack(alignment: .leading, spacing: 2) {
                Text(reading.thisWeek ? "check-in this week" : "check-in last week").font(.footnote.bold())
                Text(CheckIns.summary(reading.values)).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("client.\(card.id).checkin")
        case .empty?:
            Text("no check-in this week").font(.footnote).foregroundStyle(theme.dim)
        case .notShared?, nil:
            EmptyView()
        }
    }
}

/// Days trained in each of the last weeks, oldest first.
struct WeekBars: View {
    let weeks: [Int]
    @Environment(\.workoutTheme) private var theme
    @ScaledMetric(relativeTo: .footnote) private var height = 28.0

    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(Array(weeks.enumerated()), id: \.offset) { i, days in
                VStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(i == weeks.count - 1 ? theme.ink : theme.dim)
                        .frame(width: 20, height: max(3, height * Double(min(days, 7)) / 7))
                    Text("\(days)").font(.caption2).foregroundStyle(theme.dim)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("days trained per week, oldest first")
        .accessibilityValue(weeks.map(String.init).joined(separator: ", "))
        .accessibilityIdentifier("client.weeks")
    }
}

/// An awaiting client's code, with the web's instructions.
struct InviteCodeView: View {
    let space: CoachingSpace
    @Environment(CoachingModel.self) private var model
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        let now = model.now()
        VStack(alignment: .leading, spacing: 8) {
            if let code = space.inviteCode, !InviteCode.expired(space.inviteExpiresAt, now: now) {
                Text(InviteCode.grouped(code))
                    .font(.title3.monospaced().bold())
                    .textSelection(.enabled)
                    .accessibilityLabel("invite code \(code.map(String.init).joined(separator: " "))")
                    .accessibilityIdentifier("invite.code")
                Text(InviteCode.instructions(name: space.name, expiresAt: space.inviteExpiresAt, now: now))
                    .foregroundStyle(theme.dim).fixedSize(horizontal: false, vertical: true)
                ShareLink(item: InviteCode.grouped(code)) { Label("Share code", systemImage: "square.and.arrow.up") }
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                    .accessibilityIdentifier("invite.share")
            } else {
                Text("The invite code has expired.").foregroundStyle(theme.missText)
            }
            Button("New code", systemImage: "arrow.clockwise") { Task { await model.renewCode(space) } }
                .buttonStyle(WorkoutButtonStyle(variant: .ghost))
                .disabled(model.busy)
                .accessibilityIdentifier("invite.renew")
                .accessibilityHint("The old code stops working")
        }
    }
}
