import SwiftUI
import WorkoutDomain
import WorkoutStore

struct BodyUnitPicker: View {
    @Binding var unit: String
    let label: String
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        layout {
            Text(label).font(.subheadline.bold())
            HStack {
                ForEach(["lb", "kg"], id: \.self) { value in
                    Button(value) { unit = value }
                        .buttonStyle(WorkoutButtonStyle(variant: value == unit ? .primary : .secondary, size: .small))
                        .accessibilityLabel(value == "lb" ? "Pounds" : "Kilograms")
                        .accessibilityAddTraits(value == unit ? .isSelected : [])
                        .accessibilityIdentifier("body.unit." + value)
                }
            }
        }
    }
}

struct BodyEditor: View {
    let journal: BodyJournal
    let unit: String
    let days: BodyDay
    let save: (BodyAction) async throws -> Void
    let stale: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var date: Date
    @State private var inputUnit: String
    @State private var weight = ""
    @State private var fat = ""
    @State private var saving = false
    @State private var failure: String?
    @State private var retry = false
    @FocusState private var focused: Bool

    init(journal: BodyJournal, date: Date, unit: String, days: BodyDay,
         save: @escaping (BodyAction) async throws -> Void, stale: @escaping () async -> Void) {
        self.journal = journal
        self.unit = unit
        self.days = days
        self.save = save
        self.stale = stale
        _date = State(initialValue: days.calendar.startOfDay(for: date))
        _inputUnit = State(initialValue: unit)
    }

    private var today: Date { days.calendar.startOfDay(for: Date(timeIntervalSince1970: Double(TrainingModel.now) / 1000)) }
    private var day: String { days.key(date) }
    private var entry: RecordValue? { journal.entry(on: day) }
    private var amount: Double? { WeightEntry.parse(weight) }
    private var percent: Double? { WeightEntry.parse(fat) }
    private var badWeight: Bool { !weight.isEmpty && !(1...1500).contains(amount ?? 0) }
    private var badFat: Bool { !fat.isEmpty && !(1...80).contains(percent ?? 0) }
    private var canCommit: Bool {
        !saving && date <= today && !badWeight && !badFat && (amount != nil || percent != nil)
    }

    var body: some View {
        NavigationStack {
            ThemedForm {
                Section {
                    DatePicker("Date", selection: $date, in: ...max(today, date), displayedComponents: .date)
                        .workoutDateTint()
                        .accessibilityIdentifier("body.date")
                    HStack {
                        dayButton(-1)
                        Spacer()
                        dayButton(1)
                    }
                } footer: {
                    Text("Changing the day loads that day’s entry and replaces unsaved values.").foregroundStyle(.themeDim)
                }.disabled(saving)
                Section {
                    if entry == nil { BodyUnitPicker(unit: $inputUnit, label: "Weight unit") }
                    field("Weight (\(inputUnit))", text: $weight, id: "weight")
                    if badWeight { Text("Enter a weight from 1 to 1,500 \(inputUnit).") }
                    field("Body fat (%)", text: $fat, id: "percent")
                    if badFat { Text("Enter body fat from 1 to 80%.") }
                } footer: {
                    Text(entry == nil ? "Enter weight, body fat, or both." :
                         "Saving replaces this day’s entry. Clear a field to remove that value.")
                        .foregroundStyle(.themeDim)
                }.disabled(saving)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(entry == nil ? "Log weight" : "Edit entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving).accessibilityIdentifier("body.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: commit).disabled(!canCommit)
                        .accessibilityIdentifier("body.save")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focused = false }.workoutSystemSurface()
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let failure {
                    VStack {
                        Text(failure).font(.callout)
                        HStack {
                            if retry {
                                Button("Cancel") { self.failure = nil }
                                    .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                                Button("Retry", action: commit)
                                    .buttonStyle(WorkoutButtonStyle(variant: .primary))
                                    .disabled(!canCommit)
                                    .accessibilityIdentifier("body.retry")
                            } else {
                                Button("Reload") { Task { await stale() } }
                                    .buttonStyle(WorkoutButtonStyle(variant: .primary))
                            }
                        }
                    }
                    .padding().background(.themePanel)
                    .onAppear { UIAccessibility.post(notification: .announcement, argument: failure) }
                }
            }
            .onChange(of: day, initial: true) {
                weight = entry?["weight"].number.map { WeightEntry.format($0) } ?? ""
                fat = entry?["bodyFat"].number.map { WeightEntry.format($0) } ?? ""
                inputUnit = entry?["unit"].text ?? unit
            }
        }
        .privacySensitive().opacity(phase == .background ? 0 : 1)
        .environment(\.timeZone, days.calendar.timeZone)
        .environment(\.calendar, days.calendar)
    }

    private func dayButton(_ delta: Int) -> some View {
        let previous = delta == -1
        let target = days.calendar.date(byAdding: .day, value: delta, to: date) ?? date
        return Button(previous ? "Previous day" : "Next day", systemImage: previous ? "chevron.left" : "chevron.right") {
            date = days.calendar.startOfDay(for: target)
        }
        .labelStyle(.iconOnly).buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small, expand: false))
        .accessibilityIdentifier(previous ? "body.previous" : "body.next")
        .disabled(target > today)
    }

    private func field(_ label: String, text: Binding<String>, id: String) -> some View {
        VStack(alignment: .leading) {
            Text(label).font(.subheadline).accessibilityHidden(true)
            TextField("Optional", text: text)
                .keyboardType(.decimalPad).focused($focused)
                .frame(minHeight: 44)
                .accessibilityLabel(label).accessibilityIdentifier("body." + id)
        }
        // As the only element, the text field would get the frame of both lines. Then its middle
        // could be under the keyboard while its top still shows.
        .accessibilityElement(children: .contain)
        .editsOnTap()
    }

    private func commit() {
        guard canCommit else { return }
        failure = nil
        focused = false
        saving = true
        let action = BodyAction.save(day: day, weight: amount, bodyFat: percent, unit: inputUnit)
        Task {
            defer { saving = false }
            do { try await save(action) }
            catch StoreError.sqlite, is CocoaError {
                retry = true
                failure = "Check available storage and try again."
            } catch {
                retry = false
                failure = "This entry is unavailable or has changed. Reload and review your entries."
            }
        }
    }
}
