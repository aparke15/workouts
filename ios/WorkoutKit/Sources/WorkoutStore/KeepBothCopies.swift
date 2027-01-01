import Foundation
import WorkoutDomain

/// A preview has no allocated IDs or durable effects. The first-load writer
/// rebuilds it on confirmation while holding the original space and revision.
struct DeviceVersion {
    let program: RecordValue
    let name: RecordKey
}

extension StoreCommand {
    func deviceVersions(for reviewed: Set<RecordKey>, staged: RecordValue, at now: Int64) throws -> [DeviceVersion] {
        // Taking a moved row from either version takes it away from the
        // other program. Preserve both ends, including chains of moves.
        var neighbors = [RecordKey: Set<RecordKey>]()
        _ = try db.rows("""
            SELECT r.program_id, typeof(r.program_id), r.kind, s.payload
            FROM records r JOIN staged s ON s.owner = r.owner AND s.space = r.space
                AND s.kind = r.kind AND s.id = r.id
            WHERE r.owner = ? AND r.space = ? AND r.program_id IS NOT NULL
            """, space.bindings) { row in
                try Task.checkCancellation()
                let here = try row.recordKey()
                guard let kind = row.text(2).flatMap(RecordKind.init(rawValue:)),
                      let there = try kind.program(of: RecordValue(json: row.blob(3))), here != there else { return }
                neighbors[here, default: []].insert(there)
                neighbors[there, default: []].insert(here)
            }
        var all = reviewed, queue = Array(reviewed)
        while let id = queue.popLast() {
            for other in neighbors[id] ?? [] where all.insert(other).inserted { queue.append(other) }
        }
        let day = LocalDates(calendar: Calendar(identifier: .gregorian)).dateKey(now)
        let parents = staged["programs"].elements ?? []
        var versions = [DeviceVersion]()
        for id in all.sorted() {
            try Task.checkCancellation()
            guard try db.integer("""
                SELECT EXISTS(SELECT 1 FROM records WHERE owner = ? AND space = ?
                    AND program_id = ? AND kind <> 'programStates')
                """, space.bindings + [id.binding]) != 0 else { continue }
            let local = try programRows(.programs, program: id, includeDeleted: true).first
            let remote = parents.first { $0.id == id }
            var fields: RecordValue.Fields
            if let named = [local, remote].compactMap({ $0 }).first(where: { $0["name"].key != nil }) {
                fields = named.fields ?? [:]
            } else {
                // A deletion marker can have only IDs. Keep orphan history
                // under a separate program if neither side supplies a name.
                let plans = try programRows(.setPlans, program: id, includeDeleted: true)
                let weeks = max(1, plans.compactMap { $0["week"].int }.max() ?? 1)
                fields = ["id": .stringUnits(id), "name": "program", "weeks": .integer(Int64(weeks)),
                          "notes": "", "isTemplate": false, "createdAt": .integer(now), "updatedAt": .integer(now)]
            }
            // A copy has no state record. Keep ended programs ended and
            // leave the account's current and queued programs in control.
            if let state = try liveRows(.programStates, program: id).last {
                fields["endedAt"] = state["status"] == "ended" ? state.fields?["endedAt"] ?? state["updatedAt"] : nil
            }
            let name = DeviceCopy.name(fields["name"]?.key ?? "program", day: day)
            versions.append(DeviceVersion(program: .object(fields), name: name))
        }
        return versions
    }

    func keepDeviceVersions(_ versions: [DeviceVersion], staged: RecordValue, write: TrainingWrite) throws {
        guard receiving?.staged == true else { throw ReplicationError.loading }
        for version in versions {
            let program = version.program.id
            var fields: RecordValue.Fields = ["program": version.program]
            for kind in ProgramImport.exported where kind != .programs {
                let rows = try programRows(kind, program: program, includeDeleted: true)
                fields[kind.rawValue] = .array(rows)
            }
            let file = RecordValue.object(fields)
            let copy = DeviceCopy.remap(file, name: version.name, serverLogs: staged["setLogs"].elements ?? [],
                                        now: write.at, ids: write.ids)
            let keys = try insertRemappedProgram(file, mapped: copy, staged: staged)
            let mapping = CopyMapping(program: copy["program"].id, keys: keys)
            try moveWorkoutMetadata(from: program, to: mapping)
            if let current = try session(), RecordKey(current.programId) == program {
                try moveSession(current, to: mapping)
            }
            // Deletions here are strictly local. The staged account records
            // are applied in this same transaction, after every copy is safe.
            try db.execute("DELETE FROM records WHERE owner = ? AND space = ? AND program_id = ?",
                           space.bindings + [program.binding])
        }
        try keepAccountLineup(staged)
    }

    private func keepAccountLineup(_ staged: RecordValue) throws {
        let states = staged["programStates"].elements ?? []
        let schedule = ProgramSchedule(programs: staged["programs"].elements ?? [], states: states)
        let types = Set(schedule.current.map(\.type))
        let ids = Set(states.map(\.id))
        let stated = Set(states.filter { $0["deletedAt"] == .null }.compactMap { $0["programId"].key })
        let local = try db.rows("""
            SELECT payload FROM records WHERE owner = ? AND space = ? AND kind = 'programStates'
            """, space.bindings) { try RecordValue(json: $0.blob(0)) }
        for state in local {
            try Task.checkCancellation()
            var replaced = ids.contains(state.id)
            if let program = state["programId"].key {
                if stated.contains(program) { replaced = true }
                if state["status"] == "active" || state["status"] == "next",
                   let here = try programRows(.programs, program: program, includeDeleted: true).first,
                   types.contains(here["type"].text.flatMap(ProgramType.init) ?? .strength) {
                    replaced = true
                }
            }
            if replaced {
                try db.execute("DELETE FROM records WHERE owner = ? AND space = ? AND kind = 'programStates' AND id = ?",
                               space.bindings + [state.id.binding])
            }
        }
    }
}
