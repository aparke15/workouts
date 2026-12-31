import SwiftUI
import UniformTypeIdentifiers
import WorkoutDomain
import WorkoutStore

private extension ProgramImportDisposition {
    var action: String {
        switch self {
        case .inactive: "Import as inactive"
        case .ended: "Import as ended"
        case .template: "Import template"
        }
    }

    var explanation: String {
        switch self {
        case .inactive: "Make it current or queue it in Programs."
        case .ended: "The file has an end date. Reopen it in Programs to train with it."
        case .template: "Templates stay outside the training lineup. You can export this copy from Program files."
        }
    }
}

private extension ProgramFileStatus {
    var label: String {
        switch self {
        case .program(.active): "Active"
        case .program(.next): "Queued"
        case .program(.inactive): "Inactive"
        case .program(.ended): "Ended"
        case .draft: "Draft"
        case .template: "Template"
        }
    }
}

struct ProgramFilesView: View {
    @Environment(TrainingModel.self) private var model
    @Environment(AccountModel.self) private var account
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workoutTheme) private var theme
    @State private var entries: [ProgramFileEntry]?
    @State private var latest: RecordKey?
    @State private var review: ProgramFilePreview?
    /// Set when the reviewed program came from a spreadsheet.
    @State private var sheetTabs: [SheetTab]?
    @State private var importing = false
    @State private var exporting = false
    @State private var document: BackupExport?
    @State private var operation: Task<Void, Never>?
    @State private var notice: Notice?

    private struct Notice {
        let title, message: String
        var retry = false
    }

    var body: some View {
        NavigationStack {
            Group {
                if let review {
                    // Keep the review viewport below the navigation bar.
                    // Otherwise rows can sit behind the translucent title.
                    VStack(spacing: 0) {
                        Divider()
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                preview(review)
                            }
                            .padding()
                        }
                        .foregroundStyle(theme.ink)
                        .background(theme.base)
                    }
                } else {
                    ThemedForm {
                        if let entries {
                            library(entries)
                        } else if operation == nil {
                            Button("Reload programs", action: load)
                        }
                    }
                }
            }
            .disabled(operation != nil)
            .navigationTitle(review == nil ? "Program files" : "Review program")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if let operation {
                        Button("Cancel") { operation.cancel() }
                    } else if review != nil {
                        Button("Cancel", systemImage: "xmark") { review = nil }
                            .labelStyle(.iconOnly).tint(theme.ink)
                    } else {
                        Button("Done") { dismiss() }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if operation != nil {
                    ProgressView("Working…").padding().frame(maxWidth: .infinity).background(.themeBase)
                } else if let review {
                    Button(review.disposition.action) { confirm(review) }
                        .buttonStyle(WorkoutButtonStyle(variant: .primary))
                        .padding().frame(maxWidth: .infinity).background(theme.base)
                }
            }
            // Not alert(item:). It can ignore a tap on its button while the view
            // behind is drawn again, as when an import starts a sync.
            .alert(notice?.title ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } }),
                   presenting: notice) { notice in
                if notice.retry, let review {
                    Button("Retry") { confirm(review) }
                    Button("Cancel", role: .cancel) {}
                } else {
                    Button("OK", role: .cancel) {}
                }
            } message: { notice in
                Text(notice.message)
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json, ProgramSheet.type], allowsMultipleSelection: false) { result in
                start("Couldn’t open program") {
                    if let url = try result.get().first { try await read(url) }
                }
            } onCancellation: { importing = false }
            .fileExporter(isPresented: $exporting, item: document, contentTypes: [.json],
                          defaultFilename: document?.filename) { result in
                document = nil
                switch result {
                case .success: saved()
                case .failure(let error): report(error, title: "Couldn’t save program")
                }
            } onCancellation: { document = nil }
            .onAppear { if entries == nil { load() } }
        }
        .interactiveDismissDisabled(operation != nil)
        .onDisappear { operation?.cancel() }
    }

    @ViewBuilder private func library(_ entries: [ProgramFileEntry]) -> some View {
        if !model.canEditPrograms {
            Section {
                Text("Your trainer adds programs here. You can export them with your training history.")
                    .foregroundStyle(.themeDim).accessibilityIdentifier("program.trainerOnly")
            }
        } else {
            Section {
                Button("Import from Files", systemImage: "square.and.arrow.down", action: chooseFile)
            } footer: {
                Text("Choose one liftlog v1 program in JSON format or a training spreadsheet (.xlsx), up to 64 MiB. Each import adds a separate copy with its own history.").foregroundStyle(.themeDim)
            }
        }
        Section {
            if entries.isEmpty {
                Text("No programs yet").foregroundStyle(.themeDim)
            }
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                Button {
                    export(entry)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: entry.name).font(.headline)
                            Text(verbatim: detail(entry, number: index + 1))
                                .font(.subheadline).foregroundStyle(.themeDim)
                        }
                        Spacer()
                        Image(systemName: "square.and.arrow.up").accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Export \(entry.name)")
                .accessibilityValue(detail(entry, number: index + 1))
                .accessibilityIdentifier("program.export.\(index)")
            }
        } header: {
            Text("Export to Files · \(entries.count)").foregroundStyle(.themeDim)
        } footer: {
            Text("Each file includes training history, notes and replies. Save it somewhere private. Account records and which program is active aren’t included.").foregroundStyle(.themeDim)
        }
    }

    private func detail(_ entry: ProgramFileEntry, number: Int) -> String {
        var parts = ["#\(number)", entry.status.label]
        if entry.id == latest { parts.append("Just imported") }
        if let ms = entry.createdAt, (0...253_402_300_799_999).contains(ms) {
            parts.append(Date(timeIntervalSince1970: ms / 1000).formatted(date: .abbreviated, time: .shortened))
        }
        return parts.joined(separator: " · ")
    }

    private func reviewCard<Contents: View>(_ title: String, @ViewBuilder contents: () -> Contents) -> some View {
        WorkoutCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                contents()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func preview(_ file: ProgramFilePreview) -> some View {
        reviewCard("Program") {
            Text(verbatim: file.name).font(.headline)
            LabeledContent("Exported", value: BackupFiles.formattedDate(file.exportedAt))
            LabeledContent("Destination", value: account.restoreDestination)
            Text(file.disposition.explanation)
            Text("Your current programs won’t change. Importing again adds a separate copy.")
        }
        reviewCard("Included records · \(file.count)") {
            VStack(spacing: 4) {
                LabeledContent("Days", value: file.count(.days).formatted())
                LabeledContent("Exercises", value: file.count(.exercises).formatted())
                LabeledContent("Planned sets", value: file.count(.setPlans).formatted())
                LabeledContent("Logged sets", value: file.count(.setLogs).formatted())
                LabeledContent("Notes", value: file.count(.exerciseNotes).formatted())
                LabeledContent("Replies", value: file.count(.noteReplies).formatted())
                LabeledContent("Workouts", value: file.count(.workouts).formatted())
            }
            if file.notesLeftOut > 0 {
                Text("The file’s workout notes and their replies are left out. Only your client writes workout notes here.")
                    .accessibilityIdentifier("program.notesLeftOut")
            }
        }
        if let sheetTabs {
            reviewCard("Spreadsheet tabs · \(sheetTabs.count)") {
                ProgramSheetTabs(tabs: sheetTabs)
            }
        }
        Text("These counts include archived records. Only import files you trust.")
            .font(.subheadline).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
    }

    private func start(_ failure: String, work: @escaping @MainActor () async throws -> Void) {
        guard operation == nil else { return }
        operation = Task {
            defer { operation = nil }
            do { try await work() }
            catch { report(error, title: failure) }
        }
    }

    private func load() {
        start("Programs unavailable") {
            let (store, space) = try model.backupDestination()
            do {
                entries = try await store.command(in: space) { try $0.programFiles() }
            } catch StoreError.wrongSpace where store.isLocal {
                try await model.refreshBackupDestination()
                let (current, shown) = try model.backupDestination()
                entries = try await current.command(in: shown) { try $0.programFiles() }
            }
        }
    }

    private func chooseFile() {
        #if DEBUG
        if let dir = BackupTestFiles.directory {
            start("Couldn’t open program") {
                if ProcessInfo.processInfo.arguments.contains("-useBackupAsProgram") {
                    try await read(BackupTestFiles.source(in: dir))
                } else if let sheet = try ProgramSheetTestFile.write(in: dir) {
                    try await read(sheet)
                } else {
                    let file = dir.appending(path: "program.json")
                    if let kind = ProcessInfo.processInfo.environment["WORKOUT_TEST_PROGRAM"] {
                        let program: RecordValue = [
                            "id": "old", "name": "Legacy", "weeks": 1, "draft": true,
                            "isTemplate": .bool(kind == "Template"), "endedAt": 2, "updatedAt": 3,
                        ]
                        let data: RecordValue = [
                            "format": "liftlog", "version": 1, "program": program, "days": .array([]),
                            "exercises": .array([]), "setPlans": .array([]), "setLogs": .array([]),
                        ]
                        try data.jsonData().write(to: file, options: .atomic)
                    }
                    try await read(file)
                }
            }
            return
        }
        #endif
        importing = true
    }

    private func read(_ url: URL) async throws {
        let (store, space) = try model.backupDestination()
        let data = try await BackupFiles.read(url)
        if ProgramSheet.isSpreadsheet(url) {
            let file = try await BackupFiles.sheet(data, name: url.lastPathComponent, at: TrainingModel.now)
            let sheet = try await store.command(in: space) { try $0.previewSheetImport(file) }
            sheetTabs = sheet.tabs
            review = sheet.program
        } else {
            sheetTabs = nil
            let file = try await BackupFiles.program(data)
            review = try await store.command(in: space) { try $0.previewProgramImport(file) }
        }
    }

    private func confirm(_ file: ProgramFilePreview) {
        start("Couldn’t import program") {
            let result = try await model.importProgram(file)
            entries = result.entries
            latest = result.id
            review = nil
            notice = Notice(title: "Program imported", message: file.disposition.explanation)
        }
    }

    private func export(_ entry: ProgramFileEntry) {
        start("Couldn’t save program") {
            let (store, space) = try model.backupDestination()
            let at = TrainingModel.now
            let bytes = try await store.command(in: space) { try $0.exportProgram(entry, at: at) }
            try Task.checkCancellation()
            #if DEBUG
            if let dir = BackupTestFiles.directory {
                try bytes.write(to: dir.appending(path: "program.json"), options: .atomic)
                saved()
                return
            }
            #endif
            document = BackupExport(data: bytes, filename: "liftlog-program-\(at).json")
            exporting = true
        }
    }

    private func saved() {
        notice = Notice(title: "Program saved", message: "Keep the file somewhere private.")
    }

    private func report(_ error: Error, title: String) {
        guard !(error is CancellationError), (error as? CocoaError)?.code != .userCancelled else { return }
        let confirming = review != nil
        let retry = confirming && (BackupFiles.canRetryRestore(error) || error as? ProgramFileError == .collision)
        if !retry { review = nil }
        let message: String
        switch error {
        case PhoneBackupError.stalePreview, StoreError.wrongSpace:
            entries = nil
            latest = nil
            message = "Records on this iPhone changed. Reload programs and choose the file again."
        case ProgramFileError.fullBackup:
            message = "This is a full backup. Go back to Backups and choose Restore from Files."
        case ProgramFileError.wrongFormat, ProgramFileError.unsupportedVersion:
            message = "Choose a liftlog version 1 program file."
        case ProgramFileError.deletedProgram:
            message = "This program has been deleted. Choose a file with a program you can open."
        case ProgramFileError.unknownRecords:
            message = "This version can’t import all the contents. Keep the file and check for an app update."
        case ProgramFileError.collision:
            message = "Nothing changed. A new identifier was already in use. Retry to generate new identifiers."
        case PhoneBackupError.rowsWouldBeSkipped where confirming, PhoneBackupError.fileTooLarge where confirming:
            message = "Nothing changed. A complete phone backup would no longer fit or include every record. Check the clock and choose a smaller program."
        case is DomainError:
            message = "The program has missing, repeated or invalid records. Choose another file."
        case let problem as SheetImportError:
            message = ProgramSheet.message(problem)
        default: message = BackupFiles.message(error)
        }
        notice = Notice(title: title, message: message, retry: retry)
    }
}
