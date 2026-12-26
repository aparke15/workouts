import SwiftUI
import WorkoutDomain
import WorkoutSync

/// Client, in a trainer's space: what this trainer may see, and leaving.
/// A toggle applies at once, as on web, and then shows the server's answer,
/// never an optimistic guess. A revoked share is gone from the trainer's next read.
struct ClientSharingView: View {
    let space: CoachingSpace
    let bodyShared: Bool?
    let checkInsShared: Bool?
    @Environment(CoachingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    @State private var confirmingLeave = false

    var body: some View {
        WorkoutCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Sharing with \(space.counterpart)").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
                if bodyShared == nil || checkInsShared == nil {
                    Text("Sharing settings need a connection.").foregroundStyle(theme.dim)
                        .accessibilityIdentifier("sharing.offline")
                }
                toggle("Body weight", detail: "Your weigh-ins, read only.", on: bodyShared, checkIns: false)
                    .accessibilityIdentifier("sharing.body")
                toggle("Weekly check-ins", detail: "Sleep, soreness, energy and your note.", on: checkInsShared,
                       checkIns: true)
                    .accessibilityIdentifier("sharing.checkIns")
                Divider()
                if model.offersDepartures {
                    Button("Leave \(space.counterpart)", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                        Task {
                            await model.review(.leave)
                            confirmingLeave = model.departure != nil
                        }
                    }
                    .buttonStyle(WorkoutButtonStyle(variant: .danger))
                    .disabled(model.busy)
                    .accessibilityIdentifier("coaching.leave")
                } else {
                    DepartureNote(text: "To leave this trainer, use workout guy on the web.")
                }
            }
        }
        .departureConfirmation(isPresented: $confirmingLeave)
    }

    private func toggle(_ title: String, detail: String, on: Bool?, checkIns: Bool) -> some View {
        Toggle(isOn: Binding(get: { on ?? false }, set: { apply(checkIns: checkIns, on: $0) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.bold())
                Text(detail).font(.footnote).foregroundStyle(theme.dim)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(on == nil || model.busy)
        .accessibilityValue(on == nil ? "unknown" : on! ? "shared" : "not shared")
    }

    private func apply(checkIns: Bool, on: Bool) {
        Task {
            if checkIns {
                await model.setCheckInShare(on)
            } else {
                await model.setBodyShare(on)
            }
        }
    }
}
