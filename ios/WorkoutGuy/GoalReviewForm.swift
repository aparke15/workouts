import SwiftUI
import WorkoutDomain
import WorkoutStore

/// Where the other version of the goals comes from.
enum GoalReviewSource {
    case backup(includesAccount: Bool)
    /// `waiting` counts changes on this iPhone that haven't synced.
    case account(waiting: Int)

    fileprivate var id: String {
        switch self {
        case .backup: "backup.goals"
        case .account: "account.goals"
        }
    }

    fileprivate var name: String {
        switch self {
        case .backup: "Backup"
        case .account: "Your account"
        }
    }

    fileprivate var choice: String {
        switch self {
        case .backup: "Use backup goals"
        case .account: "Use your account’s goals"
        }
    }

    fileprivate var confirmation: String {
        switch self {
        case .backup: "Confirm choices and restore"
        case .account: "Confirm choices and sync"
        }
    }
}

/// Compares goals for a backup, a paused first load or an ordinary sync.
/// Choices belong to the exact review shown. A new one starts empty.
struct GoalReviewForm: View {
    let conflict: GoalConflict
    let source: GoalReviewSource
    let busy: Bool
    let confirm: (GoalResolution) -> Void

    private struct CopyRequest: Identifiable {
        let id = UUID()
        let review: GoalConflict
    }

    @State private var choices: [Int: GoalSide] = [:]
    @State private var copyRequest: CopyRequest?
    @State private var approvedCopy: GoalConflict?
    @AccessibilityFocusState private var focused: Bool

    var body: some View {
        Group {
            if case .account(let waiting) = source, let block = conflict.blocked {
                blockedAccount(block, waiting: waiting)
            } else if conflict.isOrdinary {
                ordinaryComparison
            } else {
                comparison
            }
        }
        .disabled(busy)
        .onAppear { focused = true }
        .onChange(of: conflict) {
            choices = [:]
            cancelCopy()
        }
        .onChange(of: busy) { if busy { cancelCopy() } }
        .sheet(item: $copyRequest, onDismiss: finishCopy) { request in
            CopyConfirmation { approved in
                guard copyRequest?.id == request.id else { return }
                approvedCopy = approved ? request.review : nil
                copyRequest = nil
            }
            .workoutSheet()
        }
    }

    private func cancelCopy() {
        approvedCopy = nil
        copyRequest = nil
    }

    // A swipe dismisses the prompt without approving anything. Wait until
    // dismissal so a stale review can present its own error immediately.
    private func finishCopy() {
        let reviewed = approvedCopy
        approvedCopy = nil
        guard !busy, let reviewed, reviewed == conflict,
              let decision = reviewed.keepBothCopies() else { return }
        confirm(decision)
    }

    // Ordinary sync pauses on one set. Let the explanation and both values
    // reflow together when text grows, clear of the fixed confirmation area.
    private var ordinaryComparison: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("We can’t tell which goal was changed last.")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityFocused($focused)
                    Text(conflict.trainerGoalOnly
                         ? "Only your trainer can change this goal. Use their current goal here or cancel to check with them."
                         : "Choose which goal to use for this set. Your logged sets still determine automatic progression.")
                    ForEach(conflict.groups.indices, id: \.self) { index in
                        goalCard(index)
                    }
                    Text(conflict.trainerGoalOnly
                         ? "Your trainer’s goal replaces this goal on your iPhone. Sync resumes. Cancel keeps both versions."
                         : "Confirming saves the chosen goal as a new edit and resumes sync. Cancel keeps both versions.")
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding()
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            confirmation
        }
        .background(.themeBase)
    }

    private var comparison: some View {
        ThemedForm {
            Section {
                Text(conflict.groups.contains(where: \.manualOnly)
                     ? "We can’t tell which goal was changed last."
                     : "Goals differ for a week you trained.")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($focused)
                if let block = conflict.blocked {
                    let message = block.message(source)
                    Label(message, systemImage: "exclamationmark.triangle")
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(message)
                        .accessibilityIdentifier("\(source.id).blocked")
                    Text("Nothing was restored. Cancel to return to Backups.")
                } else {
                    switch source {
                    case .backup(let includesAccount):
                        Text("Choose one version for each exercise and week. Your choices change goals only. If a set has two results, the workout shows the newer one.")
                        Text("Keeping this iPhone’s goals saves a new edit. Using the backup replaces the listed goals. Later open weeks may change.")
                        Text("Confirming also restores the other changes in the preview, including any deletions. This can’t be undone.")
                        Text(includesAccount ? "Account records included" : "Account records excluded")
                    case .account:
                        Text("Choose one version for each exercise and week. Logged sets are kept.")
                    }
                }
            }
            ForEach(conflict.groups.indices, id: \.self) { index in
                let group = conflict.groups[index]
                Section {
                    if group.manualOnly && conflict.blocked == nil {
                        Text("Choose the manual goal for this week. Your logged sets still determine automatic progression.")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    option(.local, group, index)
                    option(.incoming, group, index)
                } header: {
                    heading(group, index)
                }
            }
            // After the comparison, so it's on screen when the review opens.
            if case .account = source, conflict.blocked == nil {
                Section {
                    Text("Keeping this iPhone’s goals saves a new edit. Using your account’s goals replaces the listed goals here. Later open weeks may change. If a set has two results, the workout shows the newer one.")
                    Text("Your account’s workouts then join this iPhone and waiting changes are sent. If you cancel, both versions stay as they are.")
                } header: {
                    Text("When you confirm").foregroundStyle(.themeDim)
                }
            }
        }
        .safeAreaInset(edge: .bottom) { confirmation }
    }

    @ViewBuilder private var confirmation: some View {
        if conflict.blocked == nil && !busy {
            let decision = conflict.resolution(choices)
            VStack(spacing: 8) {
                Text("\(choices.count) of \(conflict.groups.count) chosen")
                    .font(.footnote).foregroundStyle(.themeDim)
                Button(source.confirmation) {
                    if let decision { confirm(decision) }
                }
                .buttonStyle(WorkoutButtonStyle(variant: .primary, readableWhenDisabled: true))
                .disabled(decision == nil)
                .accessibilityIdentifier("\(source.id).confirm")
            }
            .padding().frame(maxWidth: .infinity).background(.themeBase)
        }
    }

    private func heading(_ group: GoalConflict.Group, _ index: Int) -> some View {
        Text("\(group.programName) · \(group.exerciseName) · Week \(group.week)\n\(group.locationText)")
            .textCase(nil).font(.headline).foregroundStyle(.themeInk)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("\(source.id).\(index).header")
            .accessibilityAddTraits(.isHeader)
    }

    // Keep the copy names, consequences and action together as text sizes increase.
    private func blockedAccount(_ block: GoalConflict.Block, waiting: Int) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(block.message(source))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($focused)
                    .accessibilityIdentifier("account.goals.blocked")
                switch block {
                case .ownership: EmptyView()
                case .perSide:
                    Text("To compare goals, make Sides match in the exercise settings here or on another device. Then check again.")
                case .incompatible:
                    Text("If a day, exercise or unit changed, make both versions match and check again.")
                }
                if conflict.keepBothCopies() != nil {
                    WorkoutCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Keep both versions").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                            Text("Your account keeps the originals. This iPhone’s goals, sets, workouts and notes sync as separate programs.")
                            ForEach(conflict.copyNames.indices, id: \.self) { index in
                                Text(conflict.copyNames[index])
                                    .font(.headline)
                                    .accessibilityIdentifier("account.goals.copy.\(index)")
                            }
                            Text("Calendar and Progress count shared training once.")
                            Button("Keep both copies and sync") { copyRequest = CopyRequest(review: conflict) }
                                .buttonStyle(WorkoutButtonStyle(variant: .primary))
                                .accessibilityIdentifier("account.goals.keepBoth")
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(waiting == 1 ? "1 change waiting" : "\(waiting) changes waiting")
                        .font(.headline)
                        .accessibilityIdentifier("account.goals.waiting")
                    Text("Nothing was replaced. You can keep training. Signing out before you sync deletes waiting changes on this iPhone.")
                }
                .fixedSize(horizontal: false, vertical: true)
                // Keep the first comparison in the same layout as the copy
                // decision when Dynamic Type changes. Defer longer reviews.
                if !conflict.groups.isEmpty {
                    goalCard(0)
                    if conflict.groups.count > 1 {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(conflict.groups.indices.dropFirst(), id: \.self) { index in
                                goalCard(index)
                            }
                        }
                    }
                }
            }
            .padding()
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(.themeBase)
    }

    private func goalCard(_ index: Int) -> some View {
        let group = conflict.groups[index]
        return WorkoutCard {
            VStack(alignment: .leading, spacing: 12) {
                heading(group, index)
                option(.local, group, index)
                if conflict.isOrdinary { Divider() }
                option(.incoming, group, index)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func option(_ side: GoalSide, _ group: GoalConflict.Group, _ index: Int) -> some View {
        let local = side == .local
        let selected = choices[index] == side
        let title = local ? "Keep this iPhone’s goals" : conflict.trainerGoalOnly ? "Use trainer’s goal" : source.choice
        let version = local ? "This iPhone" : source.name
        let key = "\(source.id).\(index)." + (local ? "local" : "incoming")
        return VStack(alignment: .leading, spacing: 8) {
            if conflict.blocked == nil && !(local && conflict.trainerGoalOnly) {
                Button {
                    choices[index] = side
                } label: {
                    HStack {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .accessibilityHidden(true)
                        Text(title).font(.headline)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("\(title), \(group.programName), \(group.exerciseName), week \(group.week), \(group.locationText)")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(key)
            } else {
                Text(version).font(.headline)
            }
            let goals = group.goals(for: side)
            ForEach(goals.indices, id: \.self) { position in
                let goal = goals[position]
                VStack(alignment: .leading, spacing: 4) {
                    if group.manualOnly && conflict.blocked == nil {
                        if let manual = goal.manual {
                            Text("Set \(goal.number) · Manual \(manual.display(goal))")
                                .font(.body.weight(.medium))
                            Text(goal.continues ? "Continues into later weeks" : "This week only")
                        } else {
                            Text("Set \(goal.number) · Use automatic progression").font(.body.weight(.medium))
                        }
                    } else {
                        Text("Set \(goal.number) · \(goal.effective.display(goal))")
                            .font(.body.weight(.medium))
                        if let manual = goal.manual {
                            Text("Manual · \(manual.display(goal))")
                            Text(goal.continues ? "Continues into later weeks" : "This week only")
                            Text("Generated base · \(goal.generated.display(goal))")
                        } else {
                            Text("Generated")
                        }
                    }
                }
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("\(key).set.\(goal.number)")
            }
        }
    }
}

private struct CopyConfirmation: View {
    @Environment(\.dynamicTypeSize) private var size
    let finish: (Bool) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Keep both copies and sync?")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("account.goals.copyQuestion")
                Text("Your account keeps the original programs. This iPhone’s goals, sets, workouts and notes will sync as separate copies.")
                    .font(.body)
                Button("Create Copies and Sync") { finish(true) }
                    .buttonStyle(WorkoutButtonStyle(variant: .primary))
                    .accessibilityIdentifier("account.goals.confirmCopy")
                Button("Cancel", role: .cancel) { finish(false) }
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                    .accessibilityIdentifier("account.goals.cancelCopy")
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(24)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents(size.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private extension GoalConflict.Block {
    func message(_ source: GoalReviewSource) -> String {
        switch (self, source) {
        case (.ownership, _):
            "Only the program owner can change these goals."
        case (.incompatible, .backup):
            "The program, sets or logs no longer match safely. Keep both copies and check the original program and backup."
        case (.incompatible, .account):
            "The program, sets or logged results differ too much to settle by choosing goals."
        case (.perSide, .backup):
            "Per-side settings differ. Check whether weight, reps or time apply to each side or both sides together before restoring."
        case (.perSide, .account):
            "Per-side settings differ. This iPhone and your account count weight, reps or time differently, so the goals can’t be compared."
        }
    }
}

private extension GoalConflict.Group {
    var locationText: String {
        guard let location else { return "Position unavailable" }
        return "Day \(location.dayNumber) (\(location.dayName)) · Exercise \(location.exerciseNumber)"
    }
}

private extension GoalConflict.Values {
    func display(_ goal: GoalConflict.SetGoal) -> String {
        // Keep zeroes and full precision so distinct choices stay distinguishable.
        func amount(_ value: Double) -> String {
            if let integer = Int(exactly: value) { return String(integer) }
            return WeightEntry.format(value)
        }
        var parts = [String]()
        let weightSide = goal.perSide.weight ? " / side" : ""
        let amountSide = goal.perSide.amount ? " / side" : ""
        if let weight { parts.append("\(amount(weight)) \(goal.unit ?? "unknown unit")\(weightSide)") }
        if let reps { parts.append("\(amount(reps)) \(reps == 1 ? "rep" : "reps")\(amountSide)") }
        if let time { parts.append("\(amount(time)) sec\(amountSide)") }
        return parts.isEmpty ? "No goal" : parts.joined(separator: " · ")
    }
}
