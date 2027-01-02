import SwiftUI
import WorkoutDomain

/// Client, in a trainer's space: this week's check-in (web CheckInCard).
struct CheckInCard: View {
    @Environment(CoachingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    @State private var editing = false

    var body: some View {
        let row = model.thisWeek?.row
        let values = row.map(CheckIns.values(of:)) ?? CheckInValues()
        WorkoutCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("This week’s check-in").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                if CheckIns.hasAnything(values) {
                    Text(CheckIns.summary(values)).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("checkin.summary")
                } else {
                    Text("Tell your trainer how the week went.").foregroundStyle(theme.dim)
                }
                Button(row == nil ? "Check in" : "Edit check-in", systemImage: "square.and.pencil") { editing = true }
                    .buttonStyle(WorkoutButtonStyle(variant: row == nil ? .primary : .secondary))
                    .disabled(model.thisWeek == nil)
                    .accessibilityIdentifier("checkin.open")
            }
        }
        .sheet(isPresented: $editing) {
            CheckInSheet(start: values)
        }
    }
}

struct CheckInSheet: View {
    let start: CheckInValues
    @Environment(CoachingModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workoutTheme) private var theme
    @State private var values = CheckInValues()
    @State private var saving = false

    var body: some View {
        NavigationStack {
            ThemedForm {
                ForEach(CheckInField.allCases, id: \.self) { field in
                    ThemedSection(field.rawValue) {
                        RatingPicker(field: field, value: Binding(get: { values[field] },
                                                                  set: { values[field] = $0 }))
                    }
                }
                ThemedSection("Anything else") {
                    TextField("How did training feel?", text: $values.text, axis: .vertical)
                        .lineLimit(3...8)
                        .accessibilityIdentifier("checkin.text")
                        .editsOnTap()
                    Text("\(values.text.utf16.count) / \(Limits.checkIn)")
                        .font(.footnote).foregroundStyle(values.text.utf16.count > Limits.checkIn ? theme.bad : theme.dim)
                        .accessibilityLabel("\(values.text.utf16.count) of \(Limits.checkIn) characters")
                }
            }
            .keyboardDone()
            .navigationTitle("Check-in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("checkin.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saving = true
                        Task {
                            if await model.saveCheckIn(values) { dismiss() }
                            saving = false
                        }
                    }
                    .disabled(saving || values.text.utf16.count > Limits.checkIn)
                    .accessibilityIdentifier("checkin.save")
                }
            }
        }
        .onAppear { values = start }
        .interactiveDismissDisabled(saving)
    }
}

/// 1 to 5, or none. Tapping the chosen value again clears it, as on web.
struct RatingPicker: View {
    let field: CheckInField
    @Binding var value: Int?
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
            layout {
                ForEach(1...5, id: \.self) { n in
                    Button("\(n)") { value = value == n ? nil : n }
                        .buttonStyle(WorkoutButtonStyle(variant: value == n ? .primary : .secondary, size: .small))
                        .accessibilityLabel("\(field.rawValue) \(n) of 5")
                        .accessibilityAddTraits(value == n ? .isSelected : [])
                        .accessibilityIdentifier("checkin.\(field.rawValue).\(n)")
                }
            }
            HStack {
                Text("1 \(field.low)")
                Spacer()
                Text("5 \(field.high)")
            }
            .font(.footnote)
            .accessibilityHidden(true)
        }
    }
}
