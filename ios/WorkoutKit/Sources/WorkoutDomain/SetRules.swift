import Foundation

/// A deliberate normal set must not inherit a planned last-set type.
public enum SetChoice: String, Sendable {
    case planned, normal, warmup, drop, failure, amrap

    public func resolved(_ planned: String?) -> String? {
        switch self {
        case .planned: planned
        case .normal: nil
        default: rawValue
        }
    }
}

public enum SetRules {
    public static let types = ["warmup", "drop", "failure", "amrap"]
    public static let lastTypes = ["amrap", "drop", "failure"]
    public static func allowedTypes(_ metric: String) -> [String] {
        switch metric {
        case "weight_reps": types
        case "reps_only": ["warmup", "failure", "amrap"]
        case "time": ["warmup", "failure"]
        default: []
        }
    }
    public static func allowedLastSet(_ metric: String) -> [String] { lastTypes.filter(allowedTypes(metric).contains) }
    public static func lastSetFor(_ metric: String, _ type: String?) -> String? {
        allowedLastSet(metric).first { $0 == type }
    }
    public static func plannedType(_ exercise: RecordValue, plan: RecordValue, plans: [RecordValue]) -> String? {
        let last =
            plans.filter { $0["exerciseId"] == exercise["id"] && $0["week"] == plan["week"] }.compactMap {
                $0["setNumber"].int
            }.max() ?? 0
        return plan["setNumber"].int == last ? lastSetFor(exercise["metric"].text ?? "", exercise["lastSet"].text) : nil
    }
    public static func typeOf(_ exercise: RecordValue, plan: RecordValue, plans: [RecordValue], log: RecordValue?)
        -> String?
    {
        log?["done"] == true ? log?["type"].text : plannedType(exercise, plan: plan, plans: plans)
    }
    public static func judged(_ type: String?) -> Bool { type != "warmup" && type != "drop" }
    static func round(_ n: Double) -> Double { floor(n * 100 + 0.5) / 100 }
    public static func dropWeight(from: Double, increment: Double, unit: String) -> Double {
        let step = increment > 0 ? increment : unit == "kg" ? 2.5 : 5
        return max(0, round(floor(round(from * 0.8 / step)) * step))
    }
}

public enum Equipment {
    public static func guessPerSide(name: String, metric: String) -> RecordValue {
        guard metric != "interval", !ExerciseLibrary.key(name).isEmpty else { return [:] }
        let catalog = ExerciseLibrary.builtIn
        let equipment = catalog.find(name)?.equipment ?? []
        let dumbbells = catalog.entries.isEmpty
            ? EquipmentIndex.dumbbell.contains(ExerciseLibrary.key(name))
            : equipment.first == "dumbbell" && !equipment.contains("barbell")
        // The web expressions use ASCII word boundaries. Keep the original
        // spelling for catalog lookup and treat non-ASCII scalars as non-word
        // characters only for the English equipment and movement patterns.
        let name = String(String.UnicodeScalarView(name.unicodeScalars.map { $0.isASCII ? $0 : "#" }))
        let library = dumbbells && !name.matches(#"\bkettlebell|\bbarbell|\bcable|\bmachine"#)
        let pair = name.matches(#"\bdumbbells?\b|\bdbs?\b|\bdouble kettlebells?\b|\bkettlebells\b"#)
        let single = name.matches(
            #"\b(single|one)[- ]?(arm|hand)\b|\bgoblet\b|\bpullovers?\b|\bswings?\b|\bwindmills?\b|\bturkish\b|\bsingle (dumbbell|kettlebell)\b|\bconcentration curl|\bsingle[- ]leg (romanian )?deadlifts?\b|\bhalos?\b|\bsit-?ups?\b|\bcrunch(es)?\b|\bside bends?\b|\bsvend\b|\bhip thrusts?\b|\bjefferson\b|\bsumo squats?\b|\bside[- ]lying\b|\bpistol\b|^\s*dumbbell rows?\s*$"#
        )
        let unilateral = name.matches(
            #"\b(single|one)[- ]?(arm|leg|hand|side)(ed)?\b|\bunilateral\b|\blunges?\b|\bsplit squats?\b|\bstep[- ]?ups?\b|\bside[- ]?planks?\b|\bpistol\b|\bbulgarian\b|\bcossack\b|\bcopenhagen\b|\bconcentration curl|\bside[- ]lying\b|^\s*dumbbell rows?\s*$"#
        )
        var out = RecordValue.Fields()
        if metric == "weight_reps" && (pair || library) && !single { out["weight"] = true }
        if unilateral && !(metric == "time" && name.matches(#"\b(jump|jumping|plyo)\b"#)) { out["amount"] = true }
        return .object(out)
    }
    public static func perSide(of exercise: RecordValue) -> RecordValue {
        let metric = exercise["metric"].text ?? ""
        if metric == "interval" { return [:] }
        if exercise["perSide"] != .null { return exercise["perSide"] }
        return guessPerSide(name: exercise["name"].text ?? "", metric: metric)
    }
    public static func bar(of exercise: RecordValue) -> String {
        guard exercise["metric"] == "weight_reps" else { return "none" }
        if let bar = exercise["bar"].text { return bar }
        let original = exercise["name"].text ?? ""
        let name = String(String.UnicodeScalarView(original.unicodeScalars.map { $0.isASCII ? $0 : "#" }))
        if name.matches(#"\bez\b|\bez[- ]?bar\b|\bcurl bar\b"#) { return "ez" }
        if name.matches(#"\b(trap|hex)[- ]?bar\b"#) { return "trap" }
        if name.matches(
            #"\b(dumbbells?|dbs?|kettlebells?|kbs?|cable|machine|smith|bands?|goblet|landmine|sled|leg press|hack squat|plate|bodyweight|pistol|jump|air squats?|split squats?|bulgarian|sissy|cossack|single[- ]leg|pull-?ups?)\b"#
        ) {
            return "none"
        }
        if name.matches(#"\b(barbell|bb|squats?|deadlifts?|bench press)\b"#) { return "barbell" }
        let library = ExerciseLibrary.builtIn
        let barbell = library.entries.isEmpty
            ? EquipmentIndex.barbell.contains(ExerciseLibrary.key(original))
            : library.find(original)?.equipment.first == "barbell"
        return barbell ? "barbell" : "none"
    }
    public static func usesBar(_ exercise: RecordValue) -> Bool {
        bar(of: exercise) != "none" && perSide(of: exercise)["weight"] != true
    }
}

extension String {
    fileprivate func matches(_ pattern: String) -> Bool {
        range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
