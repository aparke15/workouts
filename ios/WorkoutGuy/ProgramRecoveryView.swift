import SwiftUI
import WorkoutDomain
import WorkoutStore

struct RecoveryNotice {
    let id = UUID()
    let title: String
    let deletion: ProgramDeletion?
    var text: String { deletion == nil ? "\(title) restored." : "\(title) deleted." }
}

struct ProgramRecoveryNotice: View {
    @Environment(TrainingModel.self) private var model
    let notice: RecoveryNotice
    let lineup: ProgramLineup

    var body: some View {
        HStack {
            Text(notice.text).font(.headline).lineLimit(3)
            Spacer()
            if let deletion = notice.deletion {
                Button {
                    guard notice.id == model.recoveryNotice?.id else { return }
                    model.save(draft: .recovery(.undo(deletion), title: notice.title, reviewing: lineup))
                } label: {
                    Text("Undo").fontWeight(.semibold).underline().frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .fixedSize()
                .accessibilityHint("Restore \(notice.title)")
            }
        }
        .padding(.horizontal)
        .background(.themeRaised)
    }
}

struct RecentlyDeleted: View {
    @Environment(TrainingModel.self) private var model
    let lineup: ProgramLineup
    @State private var expanded = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let rows = lineup.recentlyDeleted(at: model.recoveryClock)
        if model.canEditPrograms, !rows.isEmpty {
            Section {
                Button {
                    expanded.toggle()
                } label: {
                    HStack {
                        Text("Recently deleted")
                        Spacer()
                        Text("\(rows.count)")
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Recently deleted")
                .accessibilityValue("\(rows.count), \(expanded ? "expanded" : "collapsed")")
                .task(id: phase) {
                    guard phase == .active else { return }
                    while !Task.isCancelled {
                        model.refreshRecoveryClock()
                        try? await Task.sleep(for: .seconds(60))
                    }
                }
                if expanded {
                    Text("Programs with training stay here for 30 days, newest deletion first. Restoring brings back their workouts and logs.")
                        .font(.footnote)
                    let titles = ProgramCreation.titles(rows)
                    ForEach(rows, id: \.id) { row in
                        let name = titles[row.id] ?? "Untitled program"
                        let type = row["type"].text ?? "strength"
                        let timestamp = row["deletedAt"].number ?? 0
                        let date = timestamp <= 8.64e15
                            ? Date(timeIntervalSince1970: timestamp / 1000).formatted(date: .abbreviated, time: .shortened)
                            : "Unknown date"
                        Button {
                            model.save(draft: .recovery(.restore(row.id), title: name, reviewing: lineup))
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(name).font(.headline)
                                Text("\(type.capitalized) · Deleted \(date)")
                                    .font(.subheadline).foregroundStyle(.themeDim)
                                Text("Restore")
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Restore \(type) program, \(name)")
                        .accessibilityValue("Deleted \(date)")
                    }
                }
            }
        }
    }
}
