import SwiftUI
import WorkoutDomain
import WorkoutSync

/// Switching spaces, adding a client and joining a trainer (web SpaceSwitcher,
/// AddClient and JoinTrainer). Switching goes through the one lifecycle:
/// the old space's rows leave this phone before the new one shows.
struct CoachingSpacesView: View {
    let state: CoachingState
    @Environment(CoachingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    @State private var clientName = ""
    @State private var code = ""
    @FocusState private var focus: Field?

    private enum Field { case name, code }

    var body: some View {
        WorkoutCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Spaces").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                ForEach(ordered, id: \.id) { space in
                    row(space)
                }
                if state.accountType == .trainer {
                    Divider()
                    addClient
                }
                Divider()
                join
            }
        }
    }

    private var ordered: [CoachingSpace] {
        (state.personal.map { [$0] } ?? []) + state.trainers + state.clients
    }

    private func row(_ space: CoachingSpace) -> some View {
        let shown = state.shown?.id == space.id
        return Button {
            Task { await model.show(space) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(space.label).font(.body.bold())
                    if space.awaitingClient {
                        Text("waiting for \(space.name) to join").font(.footnote).foregroundStyle(theme.dim)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if shown { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
        }
        .buttonStyle(WorkoutButtonStyle(variant: shown ? .primary : .secondary))
        .disabled(shown || model.busy)
        .accessibilityAddTraits(shown ? .isSelected : [])
        .accessibilityHint(shown ? "" : "Shows this space on iPhone. Unsent changes must be sent first.")
        .accessibilityIdentifier("space.\(space.id)")
    }

    private var addClient: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Add a client").font(.headline)
            TextField("Client’s name", text: $clientName)
                .textContentType(.name)
                .submitLabel(.done)
                .focused($focus, equals: .name)
                .padding(10)
                .background(theme.raised, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityIdentifier("clients.add.name")
                .editsOnTap(reach: 0)
            Button("Add client", systemImage: "person.badge.plus") {
                Task {
                    if await model.addClient(named: clientName) != nil {
                        clientName = ""
                        focus = nil
                        await model.loadOverview()
                    }
                }
            }
            .buttonStyle(WorkoutButtonStyle(variant: .secondary))
            .disabled(ProgramCopyName(clientName) == nil || model.busy)
            .accessibilityIdentifier("clients.add")
        }
    }

    private var join: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Join a trainer").font(.headline)
            Text("Enter the 16-character code your trainer sent you.").font(.footnote).foregroundStyle(theme.dim)
            TextField("Invite code", text: $code)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body.monospaced())
                .focused($focus, equals: .code)
                .padding(10)
                .background(theme.raised, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityIdentifier("join.code")
                .editsOnTap(reach: 0)
            Button("Join", systemImage: "person.2") {
                Task {
                    if let space = await model.join(code: code) {
                        code = ""
                        focus = nil
                        await model.show(space)
                    }
                }
            }
            .buttonStyle(WorkoutButtonStyle(variant: .secondary))
            .disabled(!InviteCode.isComplete(code) || model.busy)
            .accessibilityIdentifier("join.submit")
        }
    }
}
