extension RecordKey {
    package var isDeviceCopy: Bool { DeviceCopy(self).depth > 0 }
}

/// Web ids.ts and training.ts. A kept program is independent, but the workout
/// and log IDs it inherited point back to the same training. Only aggregate
/// reads collapse these rows. Editing and exporting still use their real IDs.
struct DeviceCopy {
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
