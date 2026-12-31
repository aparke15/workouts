import Foundation

public enum ProgramImport {
    public static let format = "liftlog", version = 1
    public static let exported: [RecordKind] = [
        .programs, .days, .exercises, .setPlans, .setLogs, .exerciseNotes, .noteReplies, .workouts,
    ]
    public static let exclusions: RecordValue = ["programStates": "an imported program starts inactive"]

    /// File-level checks from db/io.ts. Individual rows use the sync validator.
    public static func parse(_ raw: RecordValue) throws -> RecordValue {
        func invalid(_ what: String) -> DomainError { DomainError("invalid file: " + what) }
        guard raw.fields != nil else { throw invalid("not an object") }
        if raw["format"].text == BackupRules.format {
            throw DomainError("that's a full backup: restore it from account → restore")
        }
        guard raw["format"].text == format else { throw invalid("not a workout guy export") }
        guard raw["version"].int == version else {
            throw invalid(
                "unsupported version "
                    + (raw.has("version") ? try raw["version"].jsString.requireString() : "undefined"))
        }
        guard raw["program"].fields != nil else { throw invalid("program") }
        for kind in exported {
            let key = kind.rawValue
            if !raw.has(key) && [.exerciseNotes, .noteReplies, .workouts].contains(kind) { continue }
            guard let rows = kind == .programs ? [raw["program"]] : raw[key].elements,
                rows.allSatisfy({ $0.fields != nil })
            else { throw invalid(key) }
            guard rows.allSatisfy(kind.isValid) else {
                throw invalid("\(kind.noun) is malformed or has values out of range")
            }
            guard Set(rows.map(\.id)).count == rows.count else { throw invalid("\(kind.noun) id appears twice") }
        }
        return raw
    }

    /// Reserve slots before rewriting references. A live plan gets its slot
    /// first even when a tombstone for the same set precedes it in the file.
    public static func remap(_ file: RecordValue, now: Int64, ids: some IDSource) -> RecordValue {
        remap(file, now: now, ids: ids, freshUnscopedMarkers: false)
    }

    package static func remap(_ file: RecordValue, now: Int64, ids: some IDSource,
                              freshUnscopedMarkers: Bool) -> RecordValue {
        remap(file, now: now, freshUnscopedMarkers: freshUnscopedMarkers) { _ in RecordKey(ids.nextID()) }
    }

    static func remap(_ file: RecordValue, now: Int64, freshUnscopedMarkers: Bool,
                      newID: (RecordKey) -> RecordKey) -> RecordValue {
        var mapping = [RecordKey: RecordKey]()
        func map(_ old: RecordKey) -> RecordKey {
            if let id = mapping[old] { return id }
            let id = newID(old)
            mapping[old] = id
            return id
        }
        let programID = map(file["program"].id)
        func withRefs(_ kind: RecordKind, _ row: RecordValue) -> RecordValue.Fields {
            var out = row.fields ?? [:]
            for (field, _) in kind.references {
                if let old = row[field].key { out[field] = .stringUnits(map(old)) }
            }
            return out
        }
        for kind in exported where kind.hasSlot {
            var taken = Set<RecordKey>()
            let rows = file[kind.rawValue].elements ?? []
            for row in rows.sorted(by: { $0.live && !$1.live }) {
                let rewritten = RecordValue.object(withRefs(kind, row))
                // With no exercise, the web fallback is constant across imports.
                // Keep such tombstones independent in a persistent store.
                if freshUnscopedMarkers && !row.live && rewritten["exerciseId"].key == nil {
                    mapping[row.id] = newID(row.id)
                    continue
                }
                // Deletion markers can lack slot fields. JS interpolates a
                // missing field as "undefined", without drawing a new ID.
                func field(_ key: String) -> RecordKey { rewritten.fields?[key]?.jsString ?? "undefined" }
                let suffix: RecordKey =
                    kind == .setPlans ? "s" + field("setNumber") : kind == .exerciseNotes ? "note" : "reply"
                let slot = kind.slotID(of: rewritten) ?? field("exerciseId") + ":w" + field("week") + ":" + suffix
                mapping[row.id] = taken.insert(slot).inserted ? slot : newID(row.id)
            }
        }
        var program = file["program"].fields ?? [:]
        program["draft"] = nil
        program["id"] = .stringUnits(programID)
        program["createdAt"] = .integer(now)
        program["updatedAt"] = .integer(now)
        var out: RecordValue.Fields = ["program": .object(program)]
        for kind in exported where kind != .programs {
            out[kind.rawValue] = .array(
                (file[kind.rawValue].elements ?? []).map { row in
                    var result = withRefs(kind, row)
                    result["id"] = .stringUnits(map(row.id))
                    result["programId"] = .stringUnits(programID)
                    result["updatedAt"] = .integer(now)
                    return .object(result)
                })
        }
        return .object(out)
    }
}

extension RecordValue {
    fileprivate var jsString: RecordKey {
        switch self {
        case .null: "null"
        case .bool(let b): RecordKey(String(b))
        case .stringUnits(let s): s
        case .integer(let n): RecordKey(String(n))
        case .fraction(let n): RecordKey(String(n))
        case .object: "[object Object]"
        case .array(let a):
            RecordKey(utf16: Array(a.map { $0 == .null ? [] : $0.jsString.units }.joined(separator: ",".utf16)))
        }
    }
}
