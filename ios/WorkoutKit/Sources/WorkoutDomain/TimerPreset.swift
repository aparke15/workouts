/// Quick starts and the editable HIIT example from the web timer screen.
public enum TimerPreset: String, CaseIterable, Sendable {
    case tabata = "Tabata", emom = "EMOM", amrap = "AMRAP", hiit = "Build a HIIT timer"

    public var timer: RecordValue {
        let block: RecordValue
        switch self {
        case .tabata: block = ["kind": "tabata", "work": 20, "rest": 10, "rounds": 8]
        case .emom: block = ["kind": "emom", "every": 60, "rounds": 10]
        case .amrap: block = ["kind": "amrap", "time": 600]
        case .hiit:
            let work: RecordValue = ["kind": "work", "time": 40]
            let rest: RecordValue = ["kind": "rest", "time": 20]
            return ["blocks": .array([work, rest, work, rest]), "repeat": 3, "restBetween": 60]
        }
        return ["blocks": .array([block]), "repeat": 1, "restBetween": 0]
    }
}
