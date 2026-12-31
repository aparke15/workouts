import SwiftUI
import WorkoutDomain
import WorkoutStore

struct BackupView: View {
    @Environment(\.dynamicTypeSize) private var size
    @Environment(TrainingModel.self) private var model
    @Environment(AccountModel.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var status: (pending: Int, refused: Int)?
    @State private var programs = false
    @State private var importing = false
    @State private var exporting = false
    @State private var review: Review?
    @State private var conflict: GoalConflict?
    @State private var ownerConfirmed = false
    @State private var confirming = false
    @State private var restored: Int?
    @State private var operation: Task<Void, Never>?
    @State private var notice: Notice?

    private struct Review {
        let data: Data
        // Keep the explicit choice even if a clock change temporarily
        // leaves no eligible account rows. The plan owns the effective choice.
        let accountChoice: Bool?
        /// Nil until the person picks another section than the first offered.
        let section: Int?
        let preview: PhoneRestorePreview
        var needsChoice: Bool { preview.availableAccountRows > 0 && accountChoice == nil }
    }

    private struct Notice: Identifiable {
        let title, message: String
        var retryRestore = false
        var resolution: GoalResolution?
        var id: String { title }
    }

    private var title: String {
        if conflict != nil { return "Review goals" }
        if restored != nil { return "Restore complete" }
        return review == nil ? "Backups" : "Review backup"
    }

    var body: some View {
        NavigationStack {
            Group {
                if let conflict, let review {
                    GoalReviewForm(conflict: conflict, source: .backup(includesAccount: review.preview.includeAccount),
                                   busy: operation != nil) { decision in
                        confirm(review, resolution: decision)
                    }
                } else {
                    Group {
                        if let review {
                            ThemedForm { reviewSections(review) }
                        } else {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 16) { backupSections }
                                    .padding()
                            }
                            .workoutListSurface()
                        }
                    }
                    .disabled(operation != nil)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if review == nil {
                    ToolbarItem(placement: .principal) {
                        Text(title).font(.headline).foregroundStyle(.themeInk).dynamicTypeSize(size)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    if operation != nil {
                        Button("Cancel") { operation?.cancel() }
                    } else if review != nil && restored == nil {
                        Button("Cancel") { clearReview() }
                    } else {
                        Button("Done", systemImage: "checkmark") { dismiss() }
                            .labelStyle(.iconOnly)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if operation != nil {
                    ProgressView("Working…").padding().frame(maxWidth: .infinity).background(.themeBase)
                } else if let review, restored == nil, conflict == nil {
                    restoreButton(review)
                }
            }
            .alert(item: $notice) { notice in
                if notice.retryRestore, let review {
                    return Alert(title: Text(notice.title), message: Text(notice.message),
                                 primaryButton: .default(Text("Retry")) {
                                     confirm(review, resolution: notice.resolution)
                                 },
                                 secondaryButton: .cancel())
                }
                return Alert(title: Text(notice.title), message: Text(notice.message), dismissButton: .default(Text("OK")))
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json], allowsMultipleSelection: false) {
                result in
                start("Couldn’t open backup") {
                    guard let url = try result.get().first else { return }
                    try await read(url)
                }
            } onCancellation: { importing = false }
            .sheet(isPresented: $programs, onDismiss: { Task { await loadStatus() } }) {
                ProgramFilesView()
            }
            .task { await loadStatus() }
        }
        .interactiveDismissDisabled(operation != nil || exporting)
        .onDisappear { operation?.cancel() }
    }

    @ViewBuilder private var backupSections: some View {
        WorkoutCard {
            VStack(alignment: .leading, spacing: 12) {
                Label(signedIn ? account.restoreDestination : "Personal space on this iPhone", systemImage: "iphone")
                if let status {
                    LabeledContent("Pending records", value: status.pending.formatted())
                    LabeledContent("Refused records", value: status.refused.formatted())
                } else {
                    Button("Check availability") { Task { await loadStatus() } }
                }
                Text(signedIn
                     ? "A backup includes every space in your account, with changes that haven’t synced yet, and your account records. In a trainer’s space it includes only your own training. The live stopwatch stays on this iPhone."
                     : "Sync is off. A backup includes your programs, training history and account records. The live stopwatch stays on this iPhone.")
                    .font(.footnote).foregroundStyle(.themeDim)
            }
        }
        VStack(spacing: 12) {
            BackupExportButton(busy: $exporting)
            if model.canRestoreBackups {
                Button("Restore from Files", systemImage: "square.and.arrow.down", action: chooseFile)
                    .disabled(exporting)
            }
        }
        .buttonStyle(WorkoutButtonStyle(variant: .secondary))
        .disabled(status == nil)
        if !model.canRestoreBackups {
            Text("Restoring while signed in isn’t available yet. You can restore the backups you save now once it is.")
                .font(.footnote).foregroundStyle(.themeDim)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("backup.restoreUnavailable")
        }
        Text("Backups contain personal data. Save a copy somewhere private before restoring. Choose On My iPhone for offline access.")
            .font(.footnote).foregroundStyle(.themeDim)
        Button("Program files", systemImage: "doc", action: { programs = true })
            .buttonStyle(WorkoutButtonStyle(variant: .secondary))
            .accessibilityIdentifier("backup.programFiles")
            .disabled(status == nil)
        Text("Import or export a single program with its training history.")
            .font(.footnote).foregroundStyle(.themeDim)
        WorkoutCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("Accepted backups").font(.headline).accessibilityAddTraits(.isHeader)
                Text("Backups from this app or the web app in JSON format, version 1. Maximum file size 64 MiB.")
                limits
            }
        }
    }

    private var limits: some View {
        Text("Up to 100,000 space records of 100,000 bytes each and 20,000 account records of 10,000 bytes each. Updates over one hour ahead are skipped.")
            .font(.footnote).foregroundStyle(.themeDim)
    }

    @ViewBuilder private func reviewSections(_ review: Review) -> some View {
        let preview = review.preview
        if let restored {
            Section {
                Label(restored == 1 ? "Restored 1 record" : "Restored \(restored) records", systemImage: "checkmark.circle")
                    .font(.headline).accessibilityIdentifier("backup.restored")
                Text("Keep the original until you’ve checked your programs and history.")
            }
        } else {
            ThemedSection("File details") {
                LabeledContent("Source", value: preview.source == "server" ? "Account backup" : "Personal phone backup")
                LabeledContent("Exported", value: BackupFiles.formattedDate(preview.exportedAt))
                LabeledContent("Destination", value: account.restoreDestination)
                ForEach(preview.summary.indices, id: \.self) { i in
                    Text(verbatim: preview.summary[i])
                }
            }
            if preview.sections.count > 1 || preview.section == nil { sectionChoice(review) }
            if preview.availableAccountRows > 0 {
                Section {
                    accountOption(false, review: review)
                    accountOption(true, review: review)
                } header: {
                    Text("Account records · \(preview.availableAccountRows)").foregroundStyle(.themeDim)
                } footer: {
                    Text("These can include body measurements, timers, check-ins and settings. Choose whether to merge them.").foregroundStyle(.themeDim)
                }
            }
        }
        ThemedSection(restored == nil ? "Proposed changes" : "Merge results") {
            if preview.section != nil {
                Text("Programs and training").font(.headline)
                Text(BackupRules.describeCounts(preview.spaceCounts)).accessibilityIdentifier("backup.space")
            }
            if preview.includeAccount {
                Text("Account records").font(.headline)
                Text(BackupRules.describeCounts(preview.accountCounts)).accessibilityIdentifier("backup.account")
            } else if !review.needsChoice {
                Text("Account records excluded")
            }
            if let skipped = BackupRules.describeSkipped(preview.skipped) {
                Label(skipped, systemImage: "exclamationmark.triangle")
                    .accessibilityIdentifier("backup.skipped")
                Text("Keep this file to recover skipped records later.")
            }
            if restored == nil {
                Text("Newer records win, including deletions. Ties usually keep this iPhone’s copy. A newer manual goal or a trained week can take priority over a generated update. You’ll review conflicting goals before saving.")
                limits
            }
        }
        if restored == nil && preview.changes > 0 {
            Section {
                Toggle("This is my backup", isOn: $ownerConfirmed)
                    .accessibilityIdentifier("backup.owner")
                    .disabled(review.needsChoice)
            } footer: {
                Text("A file can’t verify its owner. Only restore your own records.").foregroundStyle(.themeDim)
            }
        }
    }

    /// Which space of the file to restore, and why another can't go here (web RestoreSheet).
    private func sectionChoice(_ review: Review) -> some View {
        ThemedSection("Which programs") {
            ForEach(Array(review.preview.sections.enumerated()), id: \.offset) { index, section in
                let selected = review.preview.section == index
                Button {
                    guard !selected else { return }
                    start("Couldn’t update preview") {
                        try await prepare(review.data, account: review.accountChoice, section: index)
                    }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: section.label.prefix(1).uppercased() + section.label.dropFirst())
                            if let refusal = section.refusal {
                                Text(verbatim: refusal.prefix(1).uppercased() + refusal.dropFirst())
                                    .font(.footnote).foregroundStyle(.themeDim)
                            }
                        }
                        Spacer()
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle").accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .disabled(section.refusal != nil)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("backup.section.\(index)")
            }
            if review.preview.section == nil { Text("Only account records can be restored here.") }
        }
    }

    private func accountOption(_ include: Bool, review: Review) -> some View {
        let selected = review.accountChoice == include
        return Button {
            guard !selected else { return }
            ownerConfirmed = false
            start("Couldn’t update preview") { try await prepare(review.data, account: include, section: review.section) }
        } label: {
            HStack {
                Text(include ? "Include account records" : "Skip account records")
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle").accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func restoreButton(_ review: Review) -> some View {
        let preview = review.preview
        let title = review.needsChoice ? "Choose account records" :
            preview.changes == 0 ? "Nothing to restore" : "Restore records"
        return Button(title) { confirming = true }
            .buttonStyle(WorkoutButtonStyle(variant: .primary))
            .disabled(review.needsChoice || !ownerConfirmed || preview.changes == 0)
            .padding().frame(maxWidth: .infinity).background(.themeBase)
            .alert("Restore to this iPhone?", isPresented: $confirming) {
                Button("Cancel", role: .cancel) {}
                Button("Restore", role: .destructive) { confirm(review) }
            } message: {
                Text("Merge \(preview.changes) \(preview.changes == 1 ? "record" : "records"), including any deletions. \(preview.includeAccount ? "Account records included." : "Account records excluded.") This can’t be undone.")
            }
    }

    private var signedIn: Bool { model.store?.isLocal == false }

    private func start(_ failure: String, restoring: Bool = false, resolution: GoalResolution? = nil,
                       work: @escaping @MainActor () async throws -> Void) {
        guard operation == nil else { return }
        operation = Task {
            defer { operation = nil }
            do { try await work() }
            catch { report(error, title: failure, restoring: restoring, resolution: resolution) }
        }
    }

    private func report(_ error: Error, title: String, restoring: Bool = false, resolution: GoalResolution? = nil) {
        guard !(error is CancellationError), (error as? CocoaError)?.code != .userCancelled else { return }
        if case GoalReviewError.clock = error {
            notice = Notice(title: "Check the clock", message: "Nothing changed. To keep this iPhone’s goals, try again when the device clock is later than both versions.")
            return
        }
        let retry = restoring && BackupFiles.canRetryRestore(error)
        if restoring && !retry {
            conflict = nil
            ownerConfirmed = false
            // Let the owner change the account selection if that could help.
            // For an incompatible file, return to the picker entry point.
            switch error {
            case PhoneBackupError.tooManyRows(.account), PhoneBackupError.fileTooLarge:
                if review?.preview.includeAccount != true { clearReview() }
            default: clearReview()
            }
        }
        notice = Notice(title: title, message: BackupFiles.message(error, restoring: restoring), retryRestore: retry,
                        resolution: retry ? resolution : nil)
    }

    private func loadStatus() async {
        do {
            let (store, space) = try model.backupDestination()
            status = try await store.command(in: space) { try $0.backupStatus() }
        } catch {
            status = nil
            report(error, title: "Backups unavailable")
        }
    }

    private func chooseFile() {
        #if DEBUG
        if let dir = BackupTestFiles.directory {
            start("Couldn’t open backup") { try await read(BackupTestFiles.source(in: dir)) }
            return
        }
        #endif
        importing = true
    }

    private func read(_ url: URL) async throws {
        let bytes = try await BackupFiles.read(url)
        try await prepare(bytes, account: nil)
    }

    private func prepare(_ bytes: Data, account choice: Bool?, section: Int? = nil) async throws {
        let (store, space) = try model.backupDestination()
        let shown = store.isLocal ? nil : account.snapshot.context?.shownSpace?.backupInfo
        let file = try await BackupFiles.backup(bytes, now: model.backupNow)
        let preview = try await store.command(in: space) {
            try $0.previewRestore(file, section: section, includeAccount: choice == true, shown: shown)
        }
        try Task.checkCancellation()
        ownerConfirmed = false
        review = Review(data: bytes, accountChoice: choice, section: section, preview: preview)
    }

    private func clearReview() {
        conflict = nil
        review = nil
        ownerConfirmed = false
    }

    private func confirm(_ current: Review, resolution: GoalResolution? = nil) {
        guard ownerConfirmed, !current.needsChoice, current.preview.changes > 0,
              (conflict == nil) == (resolution == nil) else { return }
        start("Couldn’t restore backup", restoring: true, resolution: resolution) {
            do {
                restored = try await model.restore(current.preview, resolution: resolution)
                conflict = nil
            } catch let held as GoalConflict {
                conflict = held
            } catch GoalReviewError.changed {
                try await refresh(current)
            } catch PhoneBackupError.stalePreview {
                try await refresh(current)
            } catch StoreError.wrongSpace {
                try await refresh(current)
            }
        }
    }

    private func refresh(_ current: Review) async throws {
        clearReview()
        try await model.refreshBackupDestination()
        await loadStatus()
        try await prepare(current.data, account: current.accountChoice, section: current.section)
        notice = Notice(title: "Preview updated", message: "Records on this iPhone changed. Check the new counts and confirm ownership again.")
    }
}
