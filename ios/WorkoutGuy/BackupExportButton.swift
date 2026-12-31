import SwiftUI
import WorkoutDomain
import WorkoutStore
import WorkoutSync

/// The one way to start a backup, wherever it's offered. Signed in it reads
/// the whole account, signed out this iPhone. It shows its own progress, says
/// when there's no connection, and saves the file.
struct BackupExportButton: View {
    @Environment(TrainingModel.self) private var model
    @Environment(AccountModel.self) private var account
    @Environment(\.workoutTheme) private var theme
    var title = "Export to Files"
    /// True while the backup is being made, for a sheet that must stay open.
    var busy: Binding<Bool> = .constant(false)
    var onSaved: () -> Void = {}
    @State private var operation: Task<Void, Never>?
    @State private var progress: AccountBackup.Progress?
    @State private var partial: Partial?
    @State private var document: BackupExport?
    @State private var exporting = false
    @State private var notice: Notice?

    /// Made without the server. The person decides if that's enough.
    private struct Partial {
        let file: BackupExport
        let reason: AccountBackup.Reason
        let space: String?
    }

    private struct Notice {
        let title, message: String
    }

    var body: some View {
        VStack(spacing: 8) {
            Button(title, systemImage: "square.and.arrow.up", action: export)
                .disabled(operation != nil)
                .alert(partial?.reason == .offline ? "No connection" : "Couldn’t reach your account",
                       isPresented: Binding(get: { partial != nil }, set: { if !$0 { partial = nil } }),
                       presenting: partial) { partial in
                    Button("Save this iPhone only") { save(partial.file) }
                    Button("Cancel", role: .cancel) {}
                } message: { partial in
                    Text(Self.message(partial.space))
                }
            if operation != nil {
                HStack {
                    ProgressView()
                    Text(Self.text(progress)).font(.footnote).foregroundStyle(theme.dim)
                        .accessibilityIdentifier("backup.progress")
                    Spacer()
                    Button("Stop") { operation?.cancel() }.frame(minHeight: 44)
                        .accessibilityLabel("Stop backup").accessibilityIdentifier("backup.stop")
                }
            }
        }
        // Not alert(item:). Inside a screen that has one too, it never shows.
        .alert(notice?.title ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } }),
               presenting: notice) { _ in
            Button("OK", role: .cancel) {}
        } message: { notice in
            Text(notice.message)
        }
        .fileExporter(isPresented: $exporting, item: document, contentTypes: [.json],
                      defaultFilename: document?.filename) { result in
            document = nil
            switch result {
            case .success: saved()
            case .failure(let error): report(error)
            }
        } onCancellation: { document = nil }
        .onChange(of: operation != nil) { _, running in busy.wrappedValue = running }
        .onDisappear { operation?.cancel() }
    }

    static func message(_ space: String?) -> String {
        "This backup would have only what’s on this iPhone: \(space.map { "“\($0)” and " } ?? "")your account records. Connect and try again to save everything in your account."
    }

    static func text(_ progress: AccountBackup.Progress?) -> String {
        guard let progress else { return "Making backup…" }
        let records = "\(progress.records.formatted()) \(progress.records == 1 ? "record" : "records")"
        return progress.space > progress.spaces ? "Your account · \(records)"
            : "Space \(progress.space) of \(progress.spaces) · \(records)"
    }

    private func export() {
        guard operation == nil else { return }
        operation = Task {
            defer {
                operation = nil
                progress = nil
            }
            do {
                let at = TrainingModel.now
                let name = LocalDates(calendar: Calendar(identifier: .gregorian)).backupFileName(at: at)
                // An account that shows no space yet still has its own records.
                guard let scope = account.snapshot.context?.scope else {
                    let (store, space) = try model.backupDestination()
                    let data = try await store.command(in: space) { try $0.exportBackup(at: at) }
                    try Task.checkCancellation()
                    return save(BackupExport(data: data, filename: name))
                }
                let made = try await account.backup(in: scope, at: at) { step in
                    Task { @MainActor in if operation != nil { progress = step } }
                }
                try Task.checkCancellation()
                let file = BackupExport(data: made.data, filename: name)
                switch made.source {
                case .server: save(file)
                case .phone(let reason, let space): partial = Partial(file: file, reason: reason, space: space)
                }
            } catch { report(error) }
        }
    }

    private func save(_ file: BackupExport) {
        #if DEBUG
        if let dir = BackupTestFiles.directory {
            do {
                try file.data.write(to: dir.appending(path: "export.json"), options: .atomic)
                saved()
            } catch { report(error) }
            return
        }
        #endif
        document = file
        exporting = true
    }

    private func saved() {
        Task { await model.backupSaved() }
        notice = Notice(title: "Backup saved", message: "Check the file before removing the original data.")
        onSaved()
    }

    private func report(_ error: Error) {
        guard !(error is CancellationError), (error as? CocoaError)?.code != .userCancelled else { return }
        notice = Notice(title: "Couldn’t save backup", message: BackupFiles.message(error))
    }
}
