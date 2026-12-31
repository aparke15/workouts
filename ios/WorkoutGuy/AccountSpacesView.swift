import SwiftUI
import WorkoutDomain
import WorkoutSync

/// Which space this iPhone shows, with a way to switch (web SpaceChip). Also
/// over a space that is still loading, so a slow one is never a dead end.
struct AccountSpaceChip: View {
    @Environment(AccountModel.self) private var account
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        if account.snapshot.phase == .ready, let shown = account.snapshot.context?.shownSpace {
            Button { account.choosingSpace = true } label: {
                HStack(spacing: 6) {
                    Text(shown.title).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(theme.dim)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(theme.panel, in: Capsule())
                .overlay(Capsule().strokeBorder(theme.line))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(account.working)
            .accessibilityLabel("Showing \(shown.title). Switch")
            .accessibilityIdentifier("workout.space")
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The switcher and its alerts, presented once from the app root so a change
/// of space can't tear them down.
struct AccountSpaces: ViewModifier {
    @Environment(AccountModel.self) private var account

    func body(content: Content) -> some View {
        @Bindable var account = account
        content
            .sheet(isPresented: $account.choosingSpace) {
                AccountSpacesView().workoutSheet().modifier(AccountSpaceAlert(active: true))
            }
            .modifier(AccountSpaceAlert(active: !account.choosingSpace))
    }
}

private struct AccountSpaceAlert: ViewModifier {
    @Environment(AccountModel.self) private var account
    let active: Bool

    func body(content: Content) -> some View {
        content.alert(account.spaceProblem?.title ?? "", isPresented: Binding(
            get: { active && account.spaceProblem != nil },
            set: { if !$0 { account.spaceProblem = nil } }
        ), presenting: account.spaceProblem) { _ in
            Button("OK", role: .cancel) {}
        } message: { problem in
            Text(problem.message)
        }
    }
}

/// Switch between your own programs, your clients and your trainer (web
/// SpacesSheet). The old space's workouts leave this iPhone before the new
/// ones show. Anything unsent goes up first, or the switch is refused.
struct AccountSpacesView: View {
    @Environment(AccountModel.self) private var account
    @Environment(\.workoutTheme) private var theme

    private var busy: Bool { account.working || account.switching }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let context = account.snapshot.context, account.snapshot.phase == .ready {
                        choices(context)
                    } else {
                        Text("Sign in to see your spaces.").foregroundStyle(theme.dim)
                    }
                    if busy {
                        ProgressView("Switching").frame(maxWidth: .infinity)
                            .accessibilityIdentifier("spaces.switching")
                    }
                }
                .padding()
            }
            .navigationTitle("Switch")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { account.choosingSpace = false }
                        .accessibilityIdentifier("spaces.close")
                }
            }
            .disabled(busy)
        }
        .interactiveDismissDisabled(busy)
    }

    @ViewBuilder private func choices(_ context: AccountContext) -> some View {
        let groups = AccountSpaceGroups(context.spaces)
        if context.spaces.isEmpty {
            Text("Go online to see your other spaces.").foregroundStyle(theme.dim)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("spaces.offline")
        } else {
            section("Yours") {
                row(groups.personal, title: "My programs", detail: "Programs you write for yourself or to assign", context)
            }
            if !groups.clients.isEmpty {
                section("Clients") {
                    ForEach(groups.clients) { space in
                        row(space, title: space.name.isEmpty ? space.title : space.name,
                            detail: space.members < 2 ? "Hasn’t joined yet" : nil, context)
                    }
                }
            }
            if !groups.trainers.isEmpty {
                section(groups.trainers.count == 1 ? "Your trainer" : "Your trainers") {
                    ForEach(groups.trainers) { space in
                        row(space, title: HiddenEmail.shown(space.trainerEmail) ?? "Your trainer",
                            detail: HiddenEmail.detail(space.trainerEmail), context)
                    }
                }
            }
        }
    }

    private func section<Rows: View>(_ title: String, @ViewBuilder _ rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).foregroundStyle(theme.dim).accessibilityAddTraits(.isHeader)
            rows()
        }
    }

    /// The shown space is marked and can't be picked again. A nil space is
    /// this account's own, not made yet.
    private func row(_ space: AccountSpace?, title: String, detail: String?, _ context: AccountContext) -> some View {
        let shown = space != nil && space?.id == context.shownSpace?.id
        return Button { account.switchSpace(to: space, from: context.scope) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.bold())
                    if let detail { Text(detail).font(.footnote).foregroundStyle(theme.dim) }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                if shown {
                    Label("Showing", systemImage: "checkmark").font(.footnote.bold())
                } else {
                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(theme.dim)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(WorkoutButtonStyle(variant: .secondary, readableWhenDisabled: true))
        .disabled(shown)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(shown ? .isSelected : [])
        .accessibilityHint(shown ? "" : "Shows this space on this iPhone")
        .accessibilityIdentifier("spaces.row.\(space?.id ?? "personal")")
    }
}
