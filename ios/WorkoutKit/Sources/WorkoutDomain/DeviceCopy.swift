extension RecordKey {
    package var isDeviceCopy: Bool { DeviceCopy(self).depth > 0 }
}

/// Web ids.ts and training.ts. A kept program is independent, but the workout
/// and log IDs it inherited point back to the same training. Only aggregate
/// reads collapse these rows. Editing and exporting still use their real IDs.
package struct DeviceCopy {
    private static let prefix = Array("devcopy-".utf16)
    let origin: RecordKey
    let depth: Int

    init(_ id: RecordKey) {
        // Match /^devcopy-[^-]+-/ repeatedly, without normalizing UTF-16 IDs.
        var remainder = id.units[...]
        var count = 0
        while remainder.starts(with: Self.prefix) {
            let token = remainder.dropFirst(Self.prefix.count)
            guard let dash = token.firstIndex(of: 45), dash > token.startIndex else { break }
            remainder = token[(dash + 1)...]
            count += 1
        }
        origin = count == 0 ? id : RecordKey(utf16: Array(remainder))
        depth = count
    }

    /// Leave room for the longest slot suffix, ":w104:reply". Only drop the
    /// intervening copy tokens if keeping them would exceed that limit.
    static func copiedID(_ old: RecordKey, fresh: String) -> RecordKey {
        let token = fresh.utf16.filter { $0 != 45 }.prefix(10)
        let start = RecordKey(utf16: prefix + token + [45])
        for original in [old, DeviceCopy(old).origin] {
            let candidate = start + original
            if candidate.units.count <= Limits.id - 11 { return candidate }
        }
        return RecordKey(fresh)
    }

    package static func name(_ original: RecordKey, day: String) -> RecordKey {
        var base = original.units
        // Match only the terminal suffix. Keep the rest (including a split
        // UTF-16 pair at the name limit) byte-for-byte as on the web.
        let suffix = RecordKey(" (device copy " + day + ")")
        let pattern = Array(" (device copy 0000-00-00)".utf16)
        if base.count >= pattern.count,
           zip(base.suffix(pattern.count), pattern).allSatisfy({ unit, expected in
               expected == 48 ? (48...57).contains(unit) : unit == expected
           }) {
            base.removeLast(pattern.count)
        }
        return RecordKey(utf16: Array(base.prefix(Limits.name - suffix.units.count))) + suffix
    }

    /// Copy a program file without resetting children’s edit times. A log
    /// entered independently on each device for the same set inherits the
    /// account winner’s identity, so aggregate reads count that set once.
    package static func remap(_ file: RecordValue, name: RecordKey, serverLogs: [RecordValue],
                              now: Int64, ids: some IDSource) -> RecordValue {
        var winners = [RecordKey: RecordValue]()
        for log in serverLogs where log.live && log["programId"] == file["program"]["id"] {
            guard let slot = log["setPlanId"].key else { continue }
            if let prior = winners[slot],
               (prior["updatedAt"].number ?? 0, prior.id) >= (log["updatedAt"].number ?? 0, log.id) { continue }
            winners[slot] = log
        }
        var twins = [RecordKey: RecordKey]()
        for log in file["setLogs"].elements ?? [] {
            if let slot = log["setPlanId"].key { twins[log.id] = winners[slot]?.id }
        }
        let copy = ProgramImport.remap(file, now: now, freshUnscopedMarkers: true) { old in
            copiedID(twins[old] ?? old, fresh: ids.nextID())
        }
        var parent = copy["program"].fields ?? [:]
        parent["name"] = .stringUnits(name)
        var rows: RecordValue.Fields = ["program": .object(parent)]
        for kind in ProgramImport.exported where kind != .programs {
            let key = kind.rawValue
            rows[key] = .array(zip(file[key].elements ?? [], copy[key].elements ?? []).map { before, after in
                var fields = after.fields ?? [:]
                fields["updatedAt"] = before["updatedAt"]
                return .object(fields)
            })
        }
        return .object(rows)
    }

    /// After excluding deleted rows and programs, prefer a completed set over
    /// a skip, then the original, then the closest copy. Retain input order.
    static func countedOnce(_ rows: [RecordValue]) -> [RecordValue] {
        guard rows.contains(where: { $0.id.units.starts(with: prefix) }) else { return rows }
        var best = [RecordKey: (index: Int, rank: (Int, Int, RecordKey))]()
        for (index, row) in rows.enumerated() {
            let copy = DeviceCopy(row.id)
            let rank = (row["done"] == false ? 1 : 0, copy.depth, row.id)
            if let previous = best[copy.origin], previous.rank <= rank { continue }
            best[copy.origin] = (index, rank)
        }
        let keep = Set(best.values.map { $0.index })
        return rows.indices.compactMap { keep.contains($0) ? rows[$0] : nil }
    }
}
