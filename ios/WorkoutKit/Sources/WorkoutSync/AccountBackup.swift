import Foundation
import WorkoutDomain
import WorkoutStore

/// A finished backup file and what's in it.
public struct AccountBackup: Sendable {
    public enum Reason: Sendable, Equatable { case offline, unavailable }

    public enum Source: Sendable, Equatable {
        /// Every space the account can see.
        case server
        /// Only the shown space and what was on this phone, and why.
        case phone(Reason, space: String?)
    }

    public struct Progress: Sendable, Equatable {
        /// From 1. One past `spaces` while reading the account's own records.
        public let space, spaces: Int
        /// Read so far.
        public let records: Int
    }

    public let data: Data
    /// One line for each space and one for the account.
    public let summary: [String]
    public let source: Source

    /// Reads the file back first: a file no app can open is not a backup.
    init(_ data: Data, at: Int64, source: Source) throws {
        guard data.count <= BackupRules.maxFileBytes else { throw PhoneBackupError.fileTooLarge }
        let parsed = try BackupRules().parse(RecordValue(json: data), now: at)
        self.data = data
        self.source = source
        summary = BackupRules().summarize(parsed["backup"])
    }
}

extension AccountSpace {
    /// How a backup names this space, and what a restore compares with.
    public var backupInfo: RecordValue {
        let fallback = role == .personal ? "my programs" : role == .client ? "your trainer" : "client"
        return ["id": .string(id), "name": .string(name.isEmpty ? fallback : name),
                "role": role == .client ? "client" : "trainer", "personal": .bool(role == .personal)]
    }
}

/// Reads everything the account can see, one page at a time (web serverSnapshot).
struct BackupPages {
    let shown: String
    let spaces: () async throws -> [Membership]
    let page: (BackupPage) async throws -> Data
    let unsent: () async throws -> UnsentRecords
    /// The shown space as this phone has it. A client's holds only their own training.
    let phone: () async throws -> BackupRules.Section
    let progress: @Sendable (AccountBackup.Progress) -> Void

    /// Personal first, then clients' spaces, then trainers', by name.
    private static func ordered(_ list: [Membership]) -> [Membership] {
        func rank(_ role: SpaceRole) -> Int { role == .personal ? 0 : role == .trainer ? 1 : 2 }
        return list.sorted {
            rank($0.role) != rank($1.role) ? rank($0.role) < rank($1.role)
                : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// `before` was read from the phone before the first request.
    func read(_ before: UnsentRecords, at: Int64) async throws -> AccountBackup {
        let rules = BackupRules()
        let list = Self.ordered(try await spaces())
        // Removed from the shown space already. The next sync takes it off this
        // phone, so what's here goes in the file. Read it before anything else.
        let removed = shown != ShownSpace.local.id && !list.contains { $0.id == shown }
        let kept = removed ? try await phone() : nil
        var records = 0, bytes = 0
        var sections = [BackupRules.Section]()

        func pull(_ space: String?, _ position: Int) async throws -> RecordValue {
            func report() { progress(.init(space: position, spaces: list.count, records: records)) }
            report()
            // By ID: a row that changes between two pages comes again with a newer revision.
            var rows: [RecordKind: [RecordKey: RecordValue]] = [:]
            var after: Int64 = 0
            while true {
                try Task.checkCancellation()
                let reply = try await page(BackupPage(space: space, after: after))
                guard let arrived = try RecordValue(json: reply).elements else { throw ReplicationError.invalidResponse }
                if arrived.isEmpty { break }
                for row in arrived {
                    guard let rev = row["rev"].int, Int64(rev) > after else { throw ReplicationError.invalidResponse }
                    after = Int64(rev)
                    // A row that a sync would drop stays out here too.
                    guard let kind = row["kind"].text.flatMap(RecordKind.init(rawValue:)),
                          kind.set == (space == nil ? .account : .space), let data = row.storable(kind) else { continue }
                    rows[kind, default: [:]][data.id] = try data.sanitizedFileRow()
                }
                records += arrived.count
                report()
            }
            return BackupRules.keyed(rows.mapValues { Array($0.values) })
        }
        /// An edit can reach the server after its last page was read and before
        /// the phone is asked. Then only the first reading still has it.
        func overlay(_ server: RecordValue, _ after: UnsentRecords, _ rows: (UnsentRecords) -> RecordValue) -> RecordValue {
            rules.overlay(server: rules.overlay(server: server, phone: rows(before), pending: before.keys),
                          phone: rows(after), pending: after.keys)
        }
        func fits(_ rows: RecordValue, _ set: RecordSet) throws {
            guard rules.rowCount(rows) <= (set == .space ? BackupRules.spaceRows : BackupRules.accountRows)
            else { throw PhoneBackupError.tooManyRows(set) }
            bytes += try rows.jsonData().count
            guard bytes <= BackupRules.maxFileBytes else { throw PhoneBackupError.fileTooLarge }
        }

        for (index, space) in list.enumerated() {
            var rows = try await pull(space.id, index + 1)
            if space.id == shown { rows = overlay(rows, try await unsent(), \.space) }
            // A client's section holds only their own training.
            if space.role == .client { rows = rules.clientTraining(rows) }
            try fits(rows, .space)
            sections.append(.init(info: AccountSpace(space).backupInfo, records: rows))
        }
        if let kept, rules.rowCount(kept.records) > 0 {
            try fits(kept.records, .space)
            sections.append(kept)
        }
        let account = overlay(try await pull(nil, list.count + 1), try await unsent(), \.account)
        try fits(account, .account)
        // A space the account was just removed from reads as empty, not as an
        // error. Don't hand over a file that quietly misses part of it.
        let now = try await spaces()
        guard list.allSatisfy({ space in now.contains { $0.id == space.id && $0.role == space.role } })
        else { throw SessionError.scopeChanged }
        try Task.checkCancellation()
        return try AccountBackup(BackupRules.build(source: "server", at: at, sections: sections, account: account).jsonData(),
                                 at: at, source: .server)
    }
}
