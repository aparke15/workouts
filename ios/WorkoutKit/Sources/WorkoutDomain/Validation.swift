import Foundation

public enum Limits {
    public static let weeks = 104, sets = 50, name = 200, notes = 100_000, exerciseNote = 2000
    public static let id = 100, value = 100_000, tag = 30, tags = 10, checkIn = 1000
}

// ECMAScript trim and \s include the byte order mark and exclude U+0085.
func isWebWhitespace(_ value: UInt32) -> Bool {
    switch value {
    case 0x09...0x0d, 0x20, 0xa0, 0x1680, 0x2000...0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000, 0xfeff:
        return true
    default: return false
    }
}

extension RecordValue {
    func optional(_ check: (Self) -> Bool) -> Bool { self == .null || check(self) }
    func oneOf(_ options: [String]) -> Bool { text.map(options.contains) ?? false }
    func stringLength(_ max: Int, min: Int = 0) -> Bool {
        guard case .stringUnits(let s) = self else { return false }
        return (min...max).contains(s.units.count)
    }
    // ECMAScript trim whitespace and line terminators are all single UTF-16 units.
    var hasNonblankText: Bool {
        key?.units.contains { !isWebWhitespace(UInt32($0)) } ?? false
    }
    func within(_ min: Double = -.infinity, _ max: Double = .infinity) -> Bool {
        guard let n = number else { return false }
        return n.isFinite && min <= n && n <= max
    }
    func whole(_ min: Int, _ max: Int) -> Bool { int.map { (min...max).contains($0) } ?? false }
    var boolean: Bool { if case .bool = self { true } else { false } }
    var validID: Bool { stringLength(Limits.id, min: 1) }
    var week: Bool { whole(1, Limits.weeks) }
    var value: Bool { within(0, Double(Limits.value)) }
    var dateString: Bool { text?.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil }

    var validCounts: Bool {
        guard let fields, fields.count <= Limits.weeks else { return false }
        return fields.allSatisfy { key, v in
            guard let name = key.string, let n = Double(name.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                return false
            }
            return Self.numeric(n).week && v.whole(0, Limits.sets)
        }
    }

    package var validMark: Bool {
        if self["kind"] == "color" {
            return self["color"].oneOf([
                "accent", "red", "orange", "yellow", "lime", "green", "teal", "blue", "indigo", "purple", "pink",
                "brown", "gray", "white",
            ])
        }
        guard self["kind"] == "emoji", let s = self["emoji"].text, s.utf16.count <= 16 else { return false }
        return s.range(
            of: #"^\p{Extended_Pictographic}(?:\p{Emoji_Modifier}|\x{FE0F}|\x{200D}\p{Extended_Pictographic})*\z"#,
            options: .regularExpression) != nil
    }

    var validPlates: Bool {
        guard let fields else { return false }
        return fields.allSatisfy { unit, set in
            guard ["lb", "kg"].contains(unit), set["bar"].within(0, 1000),
                let sizes = set["plates"].elements, (1...12).contains(sizes.count)
            else { return false }
            return sizes.allSatisfy { $0.within(0.01, 200) } && Set(sizes.compactMap(\.number)).count == sizes.count
        }
    }
}

extension RecordKind {
    /// validate.ts checks the envelope even for a deletion marker.
    public func isValid(_ r: RecordValue) -> Bool {
        guard r["id"].validID, r["updatedAt"].within(0), r["createdAt"].optional({ $0.within(0) }) else { return false }
        if !r.live { return r["deletedAt"].within(0) }
        if role != nil && self != .programs && !r["programId"].validID { return false }
        let name = r["name"].stringLength(Limits.name)
        let notes = r["notes"].optional { $0.stringLength(Limits.notes) }
        let slot = r["exerciseId"].validID && r["week"].week
        switch self {
        case .programs:
            return name && notes && r["weeks"].week && r["isTemplate"].boolean
                && r["endedAt"].optional { $0.within() } && r["draft"].optional(\.boolean)
                && r["cycleWeeks"].optional(\.week)
                && r["type"].optional { $0.oneOf(["strength", "cardio", "mobility"]) }
                && r["tags"].optional { tags in
                    guard let list = tags.elements, list.count <= Limits.tags else { return false }
                    return list.allSatisfy { $0.stringLength(Limits.tag, min: 1) }
                }
        case .days:
            return name && notes && r["order"].within() && r["type"].oneOf(["strength", "cardio"])
        case .exercises:
            let p = r["progression"]
            guard name, r["dayId"].validID, r["order"].within(),
                r["metric"].oneOf(["weight_reps", "time", "reps_only", "interval"]),
                r["metric"] == "interval" ? IntervalTimer(r["timer"]) != nil : r["timer"] == .null,
                r["repRange"].stringLength(40), r["defaultSets"].whole(0, Limits.sets),
                r["startWeight"].optional(\.value), p["type"].oneOf(["none", "fixed_increment", "double_progression"]),
                p["increment"].within(0, 1000), p["unit"].oneOf(["lb", "kg"])
            else { return false }
            return r["restSeconds"].whole(0, 3600) && r["weekSetCounts"].validCounts && r["activeFromWeek"].week
                && r["activeUntilWeek"].optional { $0.whole(0, Limits.weeks) } && r["replacedById"].optional(\.validID)
                && r["perSide"].optional {
                    $0.fields != nil && $0["weight"].optional(\.boolean) && $0["amount"].optional(\.boolean)
                }
                && r["notes"].optional { $0.stringLength(Limits.exerciseNote) }
                && r["bar"].optional { $0.oneOf(["barbell", "ez", "trap", "none"]) }
                && r["swapOf"].optional(\.validID) && r["lastSet"].optional { $0.oneOf(SetRules.lastTypes) }
        case .setPlans:
            return slot && r["setNumber"].whole(1, Limits.sets)
                && ["goalWeight", "goalReps", "goalTime"].allSatisfy { r[$0].optional(\.value) }
                && r["override"].optional { o in
                    o["propagate"].boolean && ["weight", "reps", "time"].allSatisfy { o[$0].optional(\.value) }
                }
        case .setLogs:
            return slot && r["setPlanId"].validID && r["date"].within(0) && r["done"].boolean
                && ["actualWeight", "actualReps", "actualTime", "actualRounds"].allSatisfy { r[$0].optional(\.value) }
                && r["note"].optional { $0.stringLength(1000) } && r["type"].optional { $0.oneOf(SetRules.types) }
        case .exerciseNotes, .noteReplies: return slot && r["text"].stringLength(Limits.exerciseNote)
        case .workouts:
            return r["dayId"].validID && r["week"].week && r["startedAt"].within(0) && r["endedAt"].within(0)
                && r["activeMs"].within(0, Double(WorkoutTimes.maxActive))
        case .programStates:
            return r["status"].oneOf(["active", "next", "inactive", "ended"]) && r["after"].optional(\.validID)
                && r["endedAt"].optional { $0.within() }
        case .bodyEntries:
            return r["date"].dateString && r["unit"].oneOf(["lb", "kg"]) && r["weight"].optional { $0.within(1, 1500) }
                && r["bodyFat"].optional { $0.within(1, 80) }
        case .accountSettings:
            let themes =
                "system midnight graphite navy forest plum ember espresso walnut cocoa wine rosewood cherry contrast paper sand mist sage blush lilac cream parchment wheat rose petal peony daylight custom"
                .components(separatedBy: " ")
            return r["unit"].optional { $0.oneOf(["lb", "kg"]) } && r["mark"].optional(\.validMark)
                && r["workoutView"].optional { $0.oneOf(["programs", "combined"]) }
                && r["theme"].optional { $0.oneOf(themes) }
                && r["customTheme"].optional { t in
                    ["base", "ink", "accent"].allSatisfy { t[$0].text?.wholeMatch(of: /#[0-9a-fA-F]{6}/) != nil }
                }
                && r["countdown"].optional { IntervalTimer.countdownOptions.contains($0.int ?? -1) }
                && r["plates"].optional(\.validPlates)
        case .timers: return name && IntervalTimer(r["timer"]) != nil
        case .checkIns:
            let ratings = ["sleep", "soreness", "energy"].map { r[$0] }.filter { $0 != .null }
            return r["weekStart"].dateString && ratings.allSatisfy { $0.whole(1, 5) }
                && r["text"].optional { $0.stringLength(Limits.checkIn) }
                && (!ratings.isEmpty || r["text"].hasNonblankText)
        }
    }
}
