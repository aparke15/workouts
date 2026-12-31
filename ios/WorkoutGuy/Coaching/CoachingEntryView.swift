import SwiftUI
import WorkoutDomain
import WorkoutSync

/// The composable coaching screen (#122). Mount it with a CoachingModel in
/// the environment. Routes by account type and the shown space's role:
/// trainers get the clients overview, assigning and invitations; clients
/// get the weekly check-in, sharing and leaving. Without an authorized
/// session it explains that coaching is not available yet.
struct CoachingEntryView: View {
    /// An exercise's note thread to show with the space, by week.
    struct NoteRef: Identifiable, Hashable {
        let exercise: RecordKey
        let name: String
        let week: Int
        var id: Self { self }
    }

    /// Notes to show for the shown space. The workout shell passes the
    /// exercise in front of the person; the DEBUG host passes a fixture's.
    var notes: [NoteRef] = []
    @Environment(CoachingModel.self) private var model
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        Group {
            if !model.available {
                gate
            } else if let state = model.state {
                if state.accountType == nil && state.accountTypeKnown {
                    AccountTypeChooser()
                } else {
                    content(state)
                }
            } else if model.loadFailed {
                ContentUnavailableView {
                    Label("Couldn’t load coaching", systemImage: "wifi.exclamationmark")
                } actions: {
                    Button("Try again") { Task { await model.refresh() } }
                        .accessibilityIdentifier("coaching.retry")
                }
            } else {
                ProgressView("loading coaching")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("coaching.loading")
            }
        }
        .background(theme.base)
        .task { await model.refresh() }
        .alert("Couldn’t do that", isPresented: Binding(get: { model.problem != nil },
                                                    set: { if !$0 { model.problem = nil } })) {
            Button("OK", role: .cancel) { model.problem = nil }
        } message: {
            Text(model.problem?.message ?? "")
        }
        .overlay(alignment: .bottom) {
            if let notice = model.notice {
                NoticeBanner(text: notice) { model.notice = nil }
            }
        }
    }

    private var gate: some View {
        ContentUnavailableView {
            Label(model.access == .signedOut ? "Sign in to use coaching" : "Coaching isn’t available yet",
                  systemImage: "person.2")
        } description: {
            Text(model.access == .signedOut
                 ? "Sign in from the Account tab to share workouts with a trainer or coach your clients."
                 : "Trainers and clients will appear here once sign-in is ready on iPhone. Your workouts stay on this iPhone.")
        }
        .accessibilityIdentifier("coaching.gate")
    }

    @ViewBuilder
    private func content(_ state: CoachingState) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if state.lostShown {
                    WorkoutCard {
                        Label("You no longer have access to that space. Pick another below.",
                              systemImage: "exclamationmark.triangle")
                            .foregroundStyle(theme.missText)
                    }
                    .accessibilityIdentifier("coaching.lost")
                }
                if let shown = state.shown {
                    ShownSpaceHeader(space: shown)
                    if shown.isTrainerSpace {
                        CheckInCard()
                        ClientSharingView(space: shown, bodyShared: state.bodyShared, checkInsShared: state.checkInsShared)
                    } else if shown.isClientSpace {
                        TrainerSpaceActions(space: shown)
                    }
                    if !shown.personal {
                        ForEach(notes) { NoteReplyView(exercise: $0.exercise, exerciseName: $0.name, week: $0.week) }
                    }
                }
                if state.accountType == .trainer {
                    ClientsOverviewView()
                }
                CoachingSpacesView(state: state)
            }
            .padding()
        }
        .disabled(model.departing != nil)
        .refreshable { await model.refresh() }
        .accessibilityIdentifier("coaching.content")
    }
}

/// Whose space is on this phone, in the web's words.
struct ShownSpaceHeader: View {
    let space: CoachingSpace
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(space.label).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("coaching.shown")
            Text(space.isTrainerSpace ? "trained by \(space.counterpart)"
                 : space.isClientSpace ? "you train \(space.name)" : "your own programs")
                .foregroundStyle(theme.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// First run: what kind of account this is. Settles once (web chooseAccountType).
struct AccountTypeChooser: View {
    @Environment(CoachingModel.self) private var model

    var body: some View {
        WorkoutCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("How will you use workout guy?").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Button("I train myself", systemImage: "figure.strengthtraining.traditional") {
                    Task { await model.choose(.individual) }
                }
                .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                .accessibilityIdentifier("coaching.type.individual")
                Button("I train clients", systemImage: "person.2") {
                    Task { await model.choose(.trainer) }
                }
                .buttonStyle(WorkoutButtonStyle(variant: .primary))
                .accessibilityIdentifier("coaching.type.trainer")
                .accessibilityHint("Adds a clients overview, invitations and program assigning")
            }
        }
        .disabled(model.busy)
        .padding()
    }
}

/// Trainer, showing a client's space: notes to answer and deleting it.
struct TrainerSpaceActions: View {
    let space: CoachingSpace
    @Environment(CoachingModel.self) private var model

    var body: some View {
        WorkoutCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("Replies to \(space.name)’s notes appear under each exercise in the workout.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Send now", systemImage: "arrow.up.circle") { Task { await model.syncNow() } }
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                    .accessibilityIdentifier("coaching.sync")
                DepartureControl(action: .deleteSpace, space: space)
                ReportProblemLink()
            }
        }
    }
}

/// Leaves the shown trainer or deletes the shown client's space, or says why
/// this iPhone can't yet (ios/docs/trainer-client.md).
struct DepartureControl: View {
    let action: CoachingDeparture
    let space: CoachingSpace
    @Environment(CoachingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    @State private var confirming = false

    private var leaving: Bool { action == .leave }

    var body: some View {
        Group {
            switch model.state?.departures {
            case _ where model.departing == action:
                HStack(spacing: 8) {
                    ProgressView().accessibilityHidden(true)
                    Text(leaving ? "Leaving…" : "Deleting…")
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("coaching.departing")
            case .available?:
                Button(leaving ? "Leave \(space.counterpart)" : "Delete \(space.name)’s space",
                       systemImage: leaving ? "rectangle.portrait.and.arrow.right" : "trash", role: .destructive) {
                    Task {
                        await model.review(action)
                        confirming = model.departure != nil
                    }
                }
                .buttonStyle(WorkoutButtonStyle(variant: .danger))
                .disabled(model.busy)
                .accessibilityIdentifier(leaving ? "coaching.leave" : "coaching.delete")
            case .web?:
                note(leaving ? "To leave this trainer, use workout guy on the web."
                     : "To delete this space, use workout guy on the web.", id: "coaching.departures.web")
            case .needsConnection?, nil:
                note(leaving ? "Leaving this trainer needs a connection." : "Deleting this space needs a connection.",
                     id: "coaching.departures.offline")
            }
        }
        .departureConfirmation(isPresented: $confirming)
    }

    private func note(_ text: String, id: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(theme.dim)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(id)
    }
}

struct NoticeBanner: View {
    let text: String
    let dismiss: () -> Void
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Text(text).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Dismiss", systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
        }
        .padding(12)
        .foregroundStyle(theme.onInk)
        .background(theme.ink, in: RoundedRectangle(cornerRadius: 12))
        .padding()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("coaching.notice")
    }
}

extension View {
    /// The reviewed departure's exact message.
    func departureConfirmation(isPresented: Binding<Bool>) -> some View {
        modifier(DepartureConfirmation(isPresented: isPresented))
    }
}

private struct DepartureConfirmation: ViewModifier {
    @Binding var isPresented: Bool
    @Environment(CoachingModel.self) private var model

    func body(content: Content) -> some View {
        let review = model.departure
        content.confirmationDialog(review?.action == .leave ? "Leave?" : "Delete for both of you?",
                                   isPresented: $isPresented, titleVisibility: .visible, presenting: review) { review in
            Button(review.action == .leave ? "Leave" : "Delete", role: .destructive) {
                Task { await model.depart() }
            }
            .accessibilityIdentifier("coaching.depart.confirm")
            Button("Cancel", role: .cancel) { model.cancelDeparture() }
        } message: { review in
            Text(review.action == .leave && review.refused > 0
                 ? review.message + "\n\n" + CoachingCopy.refusedBeforeLeaving(review.refused) : review.message)
        }
    }
}
