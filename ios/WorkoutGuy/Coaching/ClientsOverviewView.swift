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

/// One client. Tapping it opens their space on their Workout tab. An invite's
/// buttons sit below the part that opens.
struct ClientCardView: View {
    let card: ClientCard
    @Environment(CoachingModel.self) private var model
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16)
        VStack(alignment: .leading, spacing: 0) {
            Button { Task { await model.open(card.space) } } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(card.space.name).font(.headline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if model.opening == card.id { ProgressView() }
                        else { Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(theme.dim) }
                    }
                    if card.space.awaitingClient {
                        Text("Hasn’t joined yet").foregroundStyle(theme.dim)
                    } else if let summary = card.summary {
                        summaryView(summary)
                        checkIn
                    } else {
                        Label("Couldn’t load \(card.space.name)’s training.", systemImage: "wifi.exclamationmark")
                            .foregroundStyle(theme.dim)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(16)
                .contentShape(shape)
            }
            .buttonStyle(ClientCardStyle())
            // Cards still arriving change the order, so a tap could land on another client.
            .disabled(model.loadingCards || model.busy)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(card.space.name)
            .accessibilityValue(spoken)
            .accessibilityHint("Shows this client on the Workout tab. Unsent changes are sent first.")
            .accessibilityIdentifier("client.open.\(card.id)")
            if card.space.awaitingClient {
                InviteCodeView(space: card.space).padding([.horizontal, .bottom], 16)
            }
        }
        .foregroundStyle(theme.ink)
        .background(theme.panel, in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(theme.line))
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
            Text(programs(summary)).foregroundStyle(theme.dim)
        }
        WeekBars(weeks: summary.weeks)
        HStack(spacing: 12) {
            Text(trained(summary))
            if let week = summary.lastWeek { Text("last week \(week.done)/\(week.planned)") }
        }
        .font(.footnote)
        .foregroundStyle(theme.dim)
    }

    @ViewBuilder
    private var checkIn: some View {
        if case .reading(let reading)? = card.checkIn {
            VStack(alignment: .leading, spacing: 2) {
                Text(title(reading)).font(.footnote.bold())
                Text(CheckIns.summary(reading.values)).fixedSize(horizontal: false, vertical: true)
            }
        } else if let missing {
            Text(missing).font(.footnote).foregroundStyle(theme.dim)
        }
    }

    // The same words on screen and in VoiceOver, which reads the card as one button.

    private func programs(_ summary: ClientSummary) -> String {
        summary.active.map(\.name).joined(separator: " · ")
    }

    private func trained(_ summary: ClientSummary) -> String {
        summary.lastTrained.map { "trained \(model.since($0))" } ?? "not trained yet"
    }

    private func title(_ reading: CheckInReading) -> String {
        reading.thisWeek ? "check-in this week" : "check-in last week"
    }

    private var missing: String? {
        switch card.checkIn {
        case .empty?: "no check-in this week"
        case .notShared?: "doesn’t share check-ins"
        case .reading?, nil: nil
        }
    }

    private var spoken: String {
        if card.space.awaitingClient { return "Hasn’t joined yet" }
        guard let summary = card.summary else { return "Couldn’t load their training" }
        var parts = summary.flags.map(\.text)
        if !summary.active.isEmpty { parts.append(programs(summary)) }
        parts.append(trained(summary))
        if let week = summary.lastWeek { parts.append("last week \(week.done) of \(week.planned) planned days") }
        parts.append("days trained per week, oldest first: " + summary.weeks.map(String.init).joined(separator: ", "))
        if case .reading(let reading)? = card.checkIn {
            parts.append("\(title(reading)): \(CheckIns.summary(reading.values))")
        } else if let missing {
            parts.append(missing)
        }
        return parts.joined(separator: ". ")
    }
}

/// Keeps the card readable while cards load, when it can't be tapped.
private struct ClientCardStyle: ButtonStyle {
    @Environment(\.workoutTheme) private var theme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(configuration.isPressed ? theme.raised : .clear)
    }
}

/// Days trained in each of the last weeks, oldest first. The card speaks them.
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
