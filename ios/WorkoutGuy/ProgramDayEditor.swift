import SwiftUI
import WorkoutDomain
import WorkoutStore

struct ProgramDayEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workoutTheme) private var theme
    let program: RecordKey
    @Binding var day: ProgramEdit.Day
    let mobility: Bool
    @FocusState private var focus: String?
    @State private var editing: RecordKey?
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Day name").font(.subheadline.bold())
                    WorkoutField(label: "Day name", id: "edit.day.name", prompt: "Name", text: $day.name, focus: $focus, wrapsName: true)
                    if !day.name.validName {
                        Text("Use a name of up to \(Limits.name) characters.").font(.footnote).foregroundStyle(theme.bad)
                    }
                    if !mobility {
                        Picker("Day type", selection: $day.type) {
                            ForEach(ProgramEdit.DayType.allCases, id: \.self) { kind in
                                Text(kind.rawValue.capitalized).tag(kind)
                            }
                        }
                        .pickerStyle(.menu).frame(minHeight: 44).tint(theme.ink)
                        .accessibilityIdentifier("edit.day.type")
                    }
                    Text("Day notes").font(.subheadline.bold())
                    ProgramNotesField(label: "Day notes", id: "edit.day.notes", notes: $day.notes, focus: $focus)
                }
            } footer: {
                Text("Go back to Edit program to save your changes.").foregroundStyle(theme.dim)
            }.listRowBackground(theme.panel)
            if !day.exercises.isEmpty {
                Section {
                    Text("Exercises").font(.headline).fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    let labels = Supersets.labels(day.exercises)
                    ForEach(day.exercises, id: \.id) { exercise in
                        exerciseRow(exercise, label: labels[exercise.id])
                            .moveDisabled(day.exercises.count < 2)
                    }
                    .onMove { source, destination in
                        guard let from = source.first, day.exercises.indices.contains(from) else { return }
                        day.moveExercise(day.exercises[from].id, to: destination > from ? destination - 1 : destination)
                    }
                } footer: {
                    Text("Supersets run together while their exercises are next to each other. Archiving keeps logged sets in history.")
                        .foregroundStyle(theme.dim)
                }.listRowBackground(theme.panel)
            }
            if !day.archived.isEmpty {
                ThemedSection("Archived") {
                    ForEach(day.archived, id: \.id) { row in
                        let name = row["name"].text ?? "Exercise"
                        VStack(alignment: .leading, spacing: 6) {
                            Text(name).font(.headline).fixedSize(horizontal: false, vertical: true)
                            if let replacement = row["replacedById"].key {
                                let title = day.exercises.first { $0.id == replacement }?["name"].text ?? "another exercise"
                                Text("Replaced by \(title)").foregroundStyle(theme.dim)
                            } else {
                                Button("Restore exercise", systemImage: "arrow.uturn.backward") { day.restore(row.id) }
                                    .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small))
                                    .accessibilityLabel("Restore \(name)")
                                    .accessibilityIdentifier("edit.restore.\(row.id.string ?? name)")
                            }
                        }
                    }
                }.listRowBackground(theme.panel)
            }
            EditorHistoryButton()
                .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            Button("Remove day", systemImage: "trash", role: .destructive) {
                day.removed = true
                dismiss()
            }
            .buttonStyle(WorkoutButtonStyle(variant: .danger))
            .accessibilityIdentifier("edit.day.remove")
            .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
        }
        // Show the native reorder handles without putting the program's day
        // list or any other editor into edit mode.
        .environment(\.editMode, .constant(day.exercises.count > 1 ? .active : .inactive))
        .scrollContentBackground(.hidden).background(theme.base)
        .foregroundStyle(theme.ink)
        .navigationTitle(day.isNew ? "New day" : "Edit day").navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .interactiveDismissDisabled()
        .navigationDestination(item: $editing) { id in
            if let exercise = day.exercises.first(where: { $0.id == id }) {
                ProgramEditor(program: program, editor: .editExercise(program, exercise)) { day.edit(id, $0) }
            }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", systemImage: "checkmark") { dismiss() }
                    .disabled(!day.valid)
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("edit.day.done")
            }
            ToolbarItem(placement: .keyboard) { Button("Done") { focus = nil }.workoutSystemSurface() }
        }
    }

    private func exerciseRow(_ exercise: RecordValue, label: String?) -> some View {
        let name = exercise["name"].text ?? "Exercise"
        let id = exercise.id
        return VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 4) {
                Text(label.map { "\($0) · \(name)" } ?? name).font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(exercise["defaultSets"].formatted) × \(exercise["repRange"].text ?? "")")
                    .font(.subheadline).foregroundStyle(theme.dim)
            }
            .fixedSize(horizontal: false, vertical: true)
            // Keep the action label as tall as the adjacent small controls
            // even when the native handle replaces the two move buttons.
            .frame(maxWidth: .infinity, minHeight: 45, alignment: .leading)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("edit.exercise.\(id.string ?? name)")
            .accessibilityActions {
                if let index = day.exercises.firstIndex(where: { $0.id == id }) {
                    if index > 0 {
                        Button("Move up") { day.moveExercise(id, to: index - 1) }
                    }
                    if index + 1 < day.exercises.count {
                        Button("Move down") { day.moveExercise(id, to: index + 1) }
                    }
                }
            }
            let actions = size.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
            actions {
                if exercise.phoneMetric != nil {
                    Button("Edit", systemImage: "pencil") {
                        focus = nil
                        editing = id
                    }
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small))
                    .accessibilityLabel("Edit \(name)")
                    .accessibilityIdentifier("edit.change.\(id.string ?? name)")
                }
                Button("Archive", systemImage: "archivebox") { day.archive(id) }
                    .buttonStyle(WorkoutButtonStyle(variant: .ghost, size: .small))
                    .accessibilityLabel("Archive \(name)")
                    .accessibilityIdentifier("edit.archive.\(id.string ?? name)")
            }
        }
    }
}
