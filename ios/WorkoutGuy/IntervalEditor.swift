import SwiftUI
import WorkoutDomain

struct IntervalDraft {
    enum Kind: String, CaseIterable {
        case tabata, emom, amrap, work, rest
        var name: String {
            switch self {
            case .emom, .amrap: rawValue.uppercased()
            default: rawValue.capitalized
            }
        }
    }

    struct Block: Identifiable {
        let id = UUID()
        var original: RecordValue?
        var kind: Kind
        var label = ""
        var duration: String
        var rest = "10"
        var rounds: String

        init(_ kind: Kind) {
            self.kind = kind
            rounds = kind == .tabata ? "8" : "10"
            duration = switch kind {
            case .tabata: "20"
            case .emom: "1:00"
            case .amrap: "10:00"
            case .work: "45"
            case .rest: "15"
            }
        }

        init?(_ row: RecordValue) {
            guard let kind = Kind(rawValue: row["kind"].text ?? "") else { return nil }
            self.init(kind)
            original = row
            label = row["label"].text ?? ""
            let key = kind == .tabata ? "work" : kind == .emom ? "every" : "time"
            duration = row[key].entryText
            if kind == .tabata { rest = row["rest"].entryText }
            if kind == .tabata || kind == .emom { rounds = row["rounds"].entryText }
        }

        var value: RecordValue? {
            guard let n = IntervalTimer.duration(duration), (1...3600).contains(n), label.utf16.count <= 60
            else { return nil }
            var fields: RecordValue.Fields = original?.fields ?? [:]
            fields["kind"] = .string(kind.rawValue)
            if original?["label"].text ?? "" != label {
                fields["label"] = label.isEmpty ? nil : .string(label)
            }
            switch kind {
            case .tabata, .emom:
                guard let count = Int64(rounds), (1...100).contains(count) else { return nil }
                fields["rounds"] = .integer(count)
                fields[kind == .tabata ? "work" : "every"] = .integer(Int64(n))
                if kind == .tabata {
                    guard let pause = IntervalTimer.duration(rest), pause <= 3600 else { return nil }
                    fields["rest"] = .integer(Int64(pause))
                }
            default: fields["time"] = .integer(Int64(n))
            }
            return .object(fields)
        }
    }

    private var original: RecordValue?
    init() {}

    init(_ timer: RecordValue) {
        original = timer
        blocks = timer["blocks"].elements?.compactMap(Block.init) ?? []
        repeats = timer["repeat"].int ?? 1
        rest = timer["restBetween"].entryText
        lastValidRest = rest
    }

    var blocks: [Block] = [Block(.tabata)]
    // Like the web duration input, retain the last usable value when an
    // incomplete edit disappears. A single repeat still stores the rest.
    private var lastValidRest = "0"
    var repeats = 1 {
        didSet { if repeats == 1 { rest = lastValidRest } }
    }
    var rest = "0" {
        didSet {
            if let seconds = IntervalTimer.duration(rest), seconds <= 3600 { lastValidRest = rest }
        }
    }
    var value: RecordValue? {
        let rows = blocks.compactMap(\.value)
        let pause = IntervalTimer.duration(rest)
        guard rows.count == blocks.count, let pause, pause <= 3600 else { return nil }
        var fields: RecordValue.Fields = original?.fields ?? [:]
        fields["blocks"] = .array(rows)
        fields["repeat"] = .integer(Int64(repeats))
        fields["restBetween"] = .integer(Int64(pause))
        let timer = RecordValue.object(fields)
        return IntervalTimer(timer) == nil ? nil : timer
    }
}

struct IntervalEditor: View {
    @Binding var draft: IntervalDraft
    @State private var adding = false

    var body: some View {
        ForEach($draft.blocks) { $block in
            if let i = draft.blocks.firstIndex(where: { $0.id == block.id }) {
                let title = "Block \(i + 1)"
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Image(systemName: "line.3.horizontal")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                            .draggable(block.id.uuidString)
                            .accessibilityHidden(true)
                        Text("\(title) · \(block.kind.name)").bold().accessibilityAddTraits(.isHeader)
                        Spacer()
                    }
                    HStack {
                        Button { draft.blocks.swapAt(i, i - 1) } label: { Image(systemName: "arrow.up") }
                            .accessibilityLabel("Move \(title) up").disabled(i == 0)
                        Button { draft.blocks.swapAt(i, i + 1) } label: { Image(systemName: "arrow.down") }
                            .accessibilityLabel("Move \(title) down").disabled(i + 1 == draft.blocks.count)
                        Button(role: .destructive) { draft.blocks.remove(at: i) } label: { Image(systemName: "trash") }
                            .accessibilityLabel("Remove \(title)").disabled(draft.blocks.count == 1)
                    }
                    .buttonStyle(.bordered).controlSize(.large)
                    TextField("Block name (optional)", text: $block.label).accessibilityLabel("\(title) name")
                        .accessibilityIdentifier("\(title) name")
                    let field = block.kind == .tabata ? "Work" : block.kind == .emom ? "Every" : "Time"
                    duration(field, title: title, text: $block.duration)
                    if block.kind == .tabata { duration("Rest", title: title, text: $block.rest) }
                    if block.kind == .tabata || block.kind == .emom {
                        LabeledContent("Rounds") {
                            TextField("1–100", text: $block.rounds).keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing).accessibilityLabel("\(title) rounds")
                                .accessibilityIdentifier("\(title) rounds")
                        }
                    }
                    if block.value == nil {
                        Text("Use 1–3600 seconds, 0–3600 for rest, 1–100 rounds and up to 60 characters for the name.")
                            .font(.footnote).foregroundStyle(.red)
                    }
                }
                .dropDestination(for: String.self) { values, _ in
                    guard values.count == 1,
                          let from = draft.blocks.firstIndex(where: { $0.id.uuidString == values[0] }),
                          let to = draft.blocks.firstIndex(where: { $0.id == block.id }),
                          from != to else { return false }
                    draft.blocks.move(fromOffsets: IndexSet(integer: from), toOffset: from < to ? to + 1 : to)
                    return true
                }
            }
        }
        Button("Add block", systemImage: "plus") { adding = true }
            .disabled(draft.blocks.count >= 30)
            .confirmationDialog("Choose a block", isPresented: $adding, titleVisibility: .visible) {
                ForEach(IntervalDraft.Kind.allCases, id: \.self) { kind in
                    Button(kind.name) { draft.blocks.append(.init(kind)) }
                }
            }
        Stepper("Times through · \(draft.repeats)", value: $draft.repeats, in: 1...20)
        if draft.repeats > 1 { duration("Rest between", title: "", text: $draft.rest) }
        if let value = draft.value, let timer = IntervalTimer(value) {
            Text("\(timer.describe(value)) · \(IntervalTimer.clock(timer.seconds)) total").font(.subheadline)
        } else {
            Text("Check each duration and keep the total within four hours.").foregroundStyle(.red)
        }
    }

    private func duration(_ label: String, title: String, text: Binding<String>) -> some View {
        LabeledContent(label) {
            TextField("Seconds or m:ss", text: text).multilineTextAlignment(.trailing)
                .accessibilityLabel(title.isEmpty ? label : "\(title) \(label.lowercased())")
                .accessibilityIdentifier(title.isEmpty ? label : "\(title) \(label.lowercased())")
        }
    }
}
