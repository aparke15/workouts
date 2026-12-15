import SwiftUI
import WorkoutDomain
import WorkoutStore

/// This form lives only for one held preview. Leaving it drops all choices.
struct BackupGoalReview: View {
    let conflict: GoalConflict
    let preview: PhoneRestorePreview
    let busy: Bool
    let confirm: (GoalResolution) -> Void

    @State private var choices: [Int: GoalSide] = [:]
    @AccessibilityFocusState private var focused: Bool

    var body: some View {
        Form {
            Section {
                Text("Goals differ for a week you trained.")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($focused)
                if let block = conflict.blocked {
                    Label(block.message, systemImage: "exclamationmark.triangle")
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(block.message)
                        .accessibilityIdentifier("backup.goals.blocked")
                    Text("Nothing was restored. Cancel to return to Backups.")
                } else {
                    Text("Choose one version for each exercise and week. Your choices change goals only. If a set has two results, the workout shows the newer one.")
                    Text("Keeping this iPhone’s goals saves a new edit. Using the backup replaces the listed goals. Later open weeks may change.")
                    Text("Confirming also restores the other changes in the preview, including any deletions. This can’t be undone.")
                    Text(preview.includeAccount ? "Account records included" : "Account records excluded")
                }
            }
            ForEach(conflict.groups.indices, id: \.self) { index in
                let group = conflict.groups[index]
                Section {
                    option(.local, group, index)
                    option(.incoming, group, index)
                } header: {
                    Text("\(group.programName) · \(group.exerciseName) · Week \(group.week)\n\(group.locationText)")
                        .textCase(nil).font(.headline).foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("backup.goals.\(index).header")
                        .accessibilityAddTraits(.isHeader)
                }
            }
        }
        .disabled(busy)
        .onAppear { focused = true }
        .safeAreaInset(edge: .bottom) {
            if conflict.blocked == nil && !busy {
                let decision = conflict.resolution(choices)
                VStack(spacing: 8) {
                    Text("\(choices.count) of \(conflict.groups.count) chosen")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Confirm choices and restore") {
                        if let decision { confirm(decision) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(decision == nil)
                    .accessibilityIdentifier("backup.goals.confirm")
                }
                .padding().frame(maxWidth: .infinity).background(.bar)
            }
        }
    }

    private func option(_ side: GoalSide, _ group: GoalConflict.Group, _ index: Int) -> some View {
        let local = side == .local
        let selected = choices[index] == side
        let title = local ? "Keep this iPhone’s goals" : "Use backup goals"
        let source = local ? "This iPhone" : "Backup"
        let key = "backup.goals.\(index)." + (local ? "local" : "incoming")
        return VStack(alignment: .leading, spacing: 8) {
            if conflict.blocked == nil {
                Button {
                    choices[index] = side
                } label: {
                    HStack {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .accessibilityHidden(true)
                        Text(title).font(.headline)
                        Spacer()
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("\(title), \(group.programName), \(group.exerciseName), week \(group.week), \(group.locationText)")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(key)
            } else {
                Text(source).font(.headline)
            }
            let goals = group.goals(for: side)
            ForEach(goals.indices, id: \.self) { position in
                let goal = goals[position]
                VStack(alignment: .leading, spacing: 4) {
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
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("\(key).set.\(goal.number)")
            }
        }
    }
}

private extension GoalConflict.Block {
    var message: String {
        switch self {
        case .ownership:
            "Only the program owner can change these goals."
        case .incompatible:
            "The program, sets or logs no longer match safely. Keep both copies and check the original program and backup."
        case .perSide:
            "Per-side settings differ. Check whether weight, reps or time apply to each side or both sides together before restoring."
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
