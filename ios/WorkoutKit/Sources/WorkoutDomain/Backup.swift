import Foundation

public struct BackupRules: Sendable {
    public static let format = "liftlog-backup"
    public static let version = 1
    public static let maxFileBytes = 64 * 1024 * 1024
    public static let spaceRows = 100_000, accountRows = 20_000
    public static let spaceBytes = 100_000, accountBytes = 10_000
    public static let maxAhead = 3_600_000
    private static let invalidFile = "this isn't a workout guy backup"

    let order: [RecordKey]
    public init(kindOrder: [String] = RecordKind.allCases.map(\.rawValue)) { order = kindOrder.map { RecordKey($0) } }

    /// Dictionaries have no insertion order in Swift. Reconstruct the web's
    /// iteration order at each boundary, including unrecognized future kinds.
    func ordered(_ rows: RecordValue) -> [(RecordKey, RecordValue)] {
        guard let fields = rows.fields else { return [] }
        let others = fields.keys.filter { !order.contains($0) }.sorted()
        return (order + others).compactMap { key in fields[key].map { (key, $0) } }
    }

    public static func notABackup(_ raw: RecordValue) -> String {
        raw["format"] == "liftlog" ? "that's one program's export: add it from programs → import file" : invalidFile
    }

    public func parse(_ raw: RecordValue, now: Int64) throws -> RecordValue {
        guard raw["format"].text == Self.format else { throw DomainError(Self.notABackup(raw)) }
        guard let version = raw["version"].int, version >= 1 else { throw DomainError(Self.invalidFile) }
        guard version <= Self.version else {
            throw DomainError("this file is from a newer version of the app: reopen it to update, then try again")
        }
        guard let spaces = raw["spaces"].elements, raw["account"].fields != nil else {
            throw DomainError(Self.invalidFile)
        }
        var skipped: [RecordKey: Int] = ["invalid": 0, "unknownKind": 0, "tooLarge": 0, "future": 0]
        func parseRows(_ rows: RecordValue, space: Bool) throws -> RecordValue {
            guard rows.fields != nil else { throw DomainError(Self.invalidFile) }
            let limit = space ? Self.spaceRows : Self.accountRows
            var total = 0
            var result = RecordValue.Fields()
            for (key, list) in ordered(rows) {
                guard let items = list.elements else {
                    throw DomainError("this backup is damaged: it has a list that isn't one")
                }
                total += items.count
                if total > limit {
                    throw DomainError(
                        "this backup has more than \(grouped(limit)) records in one place, more than the app can store")
                }
                guard let kind = key.string.flatMap(RecordKind.init(rawValue:)), (kind.role != nil) == space else {
                    skipped["unknownKind", default: 0] += items.count
                    continue
                }
                var seen = Set<RecordValue>()
                var kept = [RecordValue]()
                for row in items {
                    try Task.checkCancellation()
                    if let id = row.fields?["id"], id.fields == nil, id.elements == nil, !seen.insert(id).inserted {
                        throw DomainError("this backup is damaged: a record appears twice")
                    }
                    if !kind.isValid(row) {
                        skipped["invalid", default: 0] += 1
                    } else if try row.webRowByteCount() > (space ? Self.spaceBytes : Self.accountBytes) {
                        skipped["tooLarge", default: 0] += 1
                    } else if row["updatedAt"].number! > Double(now) + Double(Self.maxAhead) {
                        skipped["future", default: 0] += 1
                    } else {
                        kept.append(row)
                    }
                }
                result[key] = .array(kept)
            }
            return .object(result)
        }
        let sections = try spaces.map { s -> RecordValue in
            guard s.has("id"), s["id"].optional(\.validID), s["name"].stringLength(200),
                s["role"].oneOf(["trainer", "client"]), s["personal"].boolean, s.has("records")
            else { throw DomainError(Self.invalidFile) }
            var out = s.selecting(["id", "name", "role", "personal"])
            out["records"] = try parseRows(s["records"], space: true)
            return .object(out)
        }
        let file: RecordValue = [
            "format": raw["format"], "version": raw["version"],
            "exportedAt": raw["exportedAt"].key == nil ? "" : raw["exportedAt"],
            "source": raw["source"] == "server" ? "server" : "phone",
            "spaces": .array(sections), "account": try parseRows(raw["account"], space: false),
        ]
        return ["backup": file, "skipped": .object(skipped.mapValues { .integer(Int64($0)) })]
    }

    public func overlay(server: RecordValue, phone: RecordValue, pending: Set<RecordKey>) -> RecordValue {
        var result = RecordValue.Fields()
        for (k, _) in ordered(server) + ordered(phone) where result[k] == nil {
            var rows = [RecordValue]()
            var indices = [RecordKey: Int]()
            func put(_ row: RecordValue) {
                if let i = indices[row.id] {
                    rows[i] = row
                } else {
                    indices[row.id] = rows.count
                    rows.append(row)
                }
            }
            for row in server.fields?[k]?.elements ?? [] { put(row) }
            let kind = k.string.flatMap(RecordKind.init(rawValue:))
            for row in phone.fields?[k]?.elements ?? [] where pending.contains(k + ":" + row.id) {
                guard let i = indices[row.id] else {
                    put(row)
                    continue
                }
                let theirs = rows[i]
                let ours = (row["updatedAt"].number ?? 0) >= (theirs["updatedAt"].number ?? 0)
                rows[i] = GoalMerge.versions(kind, base: ours ? row : theirs, other: ours ? theirs : row)
            }
            result[k] = .array(rows)
        }
        return .object(result)
    }

    public func clientTraining(_ rows: RecordValue) -> RecordValue {
        var trained: Set<RecordKey> = [SlotID.oneOffs]
        for kind in RecordKind.allCases where kind.role == .log && kind.clientWritable {
            trained.formUnion((rows[kind.rawValue].elements ?? []).compactMap(kind.program))
        }
        var result = RecordValue.Fields()
        for (key, list) in ordered(rows) {
            if let kind = key.string.flatMap(RecordKind.init(rawValue:)), kind.role == .structure {
                result[key] = .array((list.elements ?? []).filter { trained.contains(kind.program(of: $0) ?? "") })
            } else {
                result[key] = list
            }
        }
        return .object(result)
    }

    public static func clientMayPush(_ kind: RecordKind, row: RecordValue) -> Bool {
        kind.role == .structure ? kind.program(of: row) == SlotID.oneOffs : kind.clientWritable
    }

    public static func restoreTarget(section: RecordValue, context: RecordValue) -> RecordValue {
        let own: RecordValue = ["ok": true, "asClient": false]
        func deny(_ why: String) -> RecordValue { ["ok": false, "why": .string(why)] }
        if context["syncOn"] != true { return own }
        let shown = context["shown"]
        if shown == .null {
            return section["personal"] == true && section["role"] == "trainer"
                ? own : deny("switch to it first: this phone isn’t showing any programs yet")
        }
        if section["role"] == "client" {
            return shown["role"] == "client" && shown["id"] == section["id"]
                ? ["ok": true, "asClient": true] : deny("switch to your trainer’s space to restore it")
        }
        if shown["role"] == "client" {
            return deny("you’re the client here: switch to your own programs to restore it")
        }
        if shown["id"] == section["id"] || (section["personal"] == true && shown["personal"] == true) { return own }
        return deny("switch to \(sectionLabel(section)) to restore it")
    }

    /// `local` may leave out everything but the clocks, except for a set plan and, for a client, structure.
    public func planRestore(
        section: RecordValue, account: RecordValue, asClient: Bool = false,
        preferPlan: (RecordValue, RecordValue) -> Bool = { _, _ in false },
        local: (RecordKind, RecordKey) throws -> RecordValue?
    ) rethrows -> RecordValue {
        var put = [RecordValue]()
        var programs = [RecordValue]()
        var seen = Set<RecordKey>()
        func merge(_ rows: RecordValue, space: Bool) throws -> RecordValue {
            var counts: [RecordKey: Int] = [
                "added": 0, "updated": 0, "keptNewer": 0, "same": 0, "deleted": 0, "trainers": 0,
            ]
            for (key, list) in ordered(rows) {
                guard let kind = key.string.flatMap(RecordKind.init(rawValue:)) else { continue }
                for row in list.elements ?? [] {
                    if space && asClient && !Self.clientMayPush(kind, row: row) {
                        counts["trainers", default: 0] += 1
                        continue
                    }
                    let here = try local(kind, row.id)
                    // A file cannot turn an existing trainer row into a
                    // client one-off by changing only its parent program.
                    if space && asClient && kind.role == .structure, let here, !Self.clientMayPush(kind, row: here) {
                        counts["trainers", default: 0] += 1
                        continue
                    }
                    var merged = row
                    if let here, let at = here["updatedAt"].number, let incoming = row["updatedAt"].number {
                        let ours = at >= incoming && !(kind == .setPlans && preferPlan(here, row))
                        merged = GoalMerge.versions(kind, base: ours ? here : row, other: ours ? row : here)
                        if ours, merged == here {
                            counts[at == incoming ? "same" : "keptNewer", default: 0] += 1
                            continue
                        }
                    }
                    counts[here == nil ? "added" : "updated", default: 0] += 1
                    if !merged.live && here?.live != false { counts["deleted", default: 0] += 1 }
                    put.append(["kind": .stringUnits(key), "row": merged])
                    if space, let id = kind.program(of: row), !id.units.isEmpty, seen.insert(id).inserted {
                        programs.append(.stringUnits(id))
                    }
                }
            }
            return .object(counts.mapValues { .integer(Int64($0)) })
        }
        let spaceCounts = try merge(section["records"], space: true)
        let accountCounts = try merge(account, space: false)
        return ["put": .array(put), "space": spaceCounts, "account": accountCounts, "programs": .array(programs)]
    }
}

extension BackupRules {
    /// A phone without an account: one section (web PHONE_SPACE).
    public static let phoneSpace: RecordValue = ["id": .null, "name": "this phone", "role": "trainer", "personal": true]

    /// One space in a file: which space it is, and its rows by kind.
    public struct Section: Sendable {
        public let info, records: RecordValue

        public init(info: RecordValue, records: RecordValue) {
            self.info = info
            self.records = records
        }
    }

    /// Web buildBackup: every kind in order, rows by id.
    public static func build(source: String, at: Int64, sections: [Section], account: RecordValue) -> RecordValue {
        func ordered(account: Bool, _ rows: RecordValue) -> RecordValue {
            var result = RecordValue.Fields()
            for kind in RecordKind.allCases where (kind.role == nil) == account {
                result[kind.rawValue] = .array((rows[kind.rawValue].elements ?? []).sorted { $0.id < $1.id })
            }
            return .object(result)
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let spaces = sections.map { section -> RecordValue in
            var fields = section.info.selecting(["id", "name", "role", "personal"])
            fields["records"] = ordered(account: false, section.records)
            return .object(fields)
        }
        return [
            "format": .string(format), "version": .integer(Int64(version)), "source": .string(source),
            "exportedAt": .string(formatter.string(from: Date(timeIntervalSince1970: Double(at) / 1000))),
            "spaces": .array(spaces), "account": ordered(account: true, account),
        ]
    }

    /// How `overlay` names a record that hasn't reached the server.
    public static func pendingKey(_ kind: RecordKind, _ id: RecordKey) -> RecordKey { RecordKey(kind.rawValue) + ":" + id }

    public static func keyed(_ rows: [RecordKind: [RecordValue]]) -> RecordValue {
        var fields = RecordValue.Fields()
        for (kind, list) in rows { fields[kind.rawValue] = .array(list) }
        return .object(fields)
    }

    /// Same single anonymous section as buildBackup with PHONE_SPACE.
    public static func phoneSnapshot(_ rows: [RecordKind: [RecordValue]], at: Int64) -> RecordValue {
        let rows = keyed(rows)
        return build(source: "phone", at: at, sections: [Section(info: phoneSpace, records: rows)], account: rows)
    }

    /// The section web's restore sheet starts on: the shown space, then the
    /// person's own programs, then the first one this phone can take.
    public static func defaultSection(_ sections: [RecordValue], context: RecordValue) -> Int? {
        let ok = sections.map { restoreTarget(section: $0, context: context)["ok"] == true }
        let shown = context["shown"]["id"]
        return sections.indices.first { ok[$0] && sections[$0]["id"] != .null && sections[$0]["id"] == shown }
            ?? sections.indices.first { ok[$0] && sections[$0]["personal"] == true }
            ?? ok.firstIndex(of: true)
    }
}
