import SwiftUI
import WorkoutDomain
import WorkoutStore
import WorkoutSync

struct ProgramEditingView: View {
    @Environment(TrainingModel.self) private var model
    let id: RecordKey
    let lineup: ProgramLineup
    var repeatCycle = false
    @State private var loaded: ProgramEdit?
    @State private var failed = false

    var body: some View {
        Group {
            if let loaded {
                ProgramEditForm(edit: loaded, titles: ProgramTitles(lineup.schedule))
            } else if failed {
                ContentUnavailableView {
                    Label("Couldn’t open this program", systemImage: "arrow.triangle.2.circlepath")
                } description: {
                    Text("Review the latest program list before editing.")
                } actions: {
                    Button("Reload programs") { Task { await model.refreshPrograms() } }
                }
            } else {
                ProgressView("Opening program")
            }
        }
        .task(id: id) {
            guard loaded == nil else { return }
            do {
                let key = id, review = lineup
                var value = try await model.readProgramReview { try $0.programEdit(key, reviewing: review) }
                guard !Task.isCancelled else { return }
                if repeatCycle, value.maxCycles > 0 { value.length = .addCycles(1) }
                loaded = value
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

private struct ProgramEditForm: View {
    @Environment(TrainingModel.self) private var model
    @Environment(AccountModel.self) private var account
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workoutTheme) private var theme
    @FocusState private var focus: String?
    @State var edit: ProgramEdit
    let titles: ProgramTitles
    @State private var dayID: RecordKey?
    @State private var tag = ""
    @State private var confirming = false
    @State private var discarding = false

    private var pendingTag: RecordKey? { ProgramTags.clean([tag]).first }
    private var tagFits: Bool {
        guard let pendingTag else { return true }
        return pendingTag.string != nil && (edit.tags.contains(pendingTag) || edit.tags.count < Limits.tags)
    }
    private var changed: Bool { edit.hasChanges || pendingTag != nil }
    private var canSave: Bool { changed && edit.valid && tagFits && !model.saving }

    var body: some View {
        ScrollViewReader { proxy in
            form
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.containerSize.height - geometry.contentInsets.bottom
                } action: { old, new in
                    // The keyboard toolbar can cover the field and its adjacent Add button.
                    if new < old, focus == "edit.tag" {
                        proxy.scrollTo("edit.tag", anchor: .center)
                    }
                }
        }
    }

    private var form: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Program name").font(.subheadline.bold())
                    WorkoutField(label: "Program name", id: "edit.name", prompt: "Name", text: $edit.name, focus: $focus, wrapsName: true)
                    if !edit.name.validName {
                        Text("Use a name of up to \(Limits.name) characters.").font(.footnote).foregroundStyle(theme.bad)
                    }
                    Picker("Program type", selection: $edit.type) {
                        ForEach(ProgramType.allCases, id: \.self) { type in
                            Text(type.rawValue.capitalized).tag(type)
                        }
                    }
                    .pickerStyle(.menu).tint(theme.ink).frame(minHeight: 44)
                    .accessibilityIdentifier("edit.type")
                    if !edit.displaced.isEmpty {
                        Text(displacement).font(.subheadline).foregroundStyle(theme.dim)
                    }
                }
            }.listRowBackground(theme.panel)
            ThemedSection("Weeks") { ProgramLengthControls(edit: $edit) }
                .listRowBackground(theme.panel)
            dayList
            if CoachingPolicy.showsTagFilter(in: account.snapshot.context?.shownSpace?.coaching) {
                ThemedSection("Tags") {
                    if !edit.tags.isEmpty { savedTags }
                    tagEntry.id("edit.tag")
                }.listRowBackground(theme.panel)
            }
            ThemedSection("Program notes") {
                ProgramNotesField(label: "Program notes", id: "edit.notes", notes: $edit.notes, focus: $focus)
            }.listRowBackground(theme.panel)
            EditorHistoryButton()
                .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
        }
        .scrollContentBackground(.hidden).background(theme.base)
        .foregroundStyle(theme.ink)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Edit program").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .interactiveDismissDisabled(changed || model.saving)
        .disabled(model.saving)
        .navigationDestination(item: $dayID) { id in
            if let index = edit.days.firstIndex(where: { $0.id == id }) {
                ProgramDayEditor(program: edit.id, day: $edit.days[index], mobility: edit.type == .mobility)
            }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", systemImage: "xmark") {
                    if changed { discarding = true } else { dismiss() }
                }.disabled(model.saving)
                .labelStyle(.iconOnly)
                .accessibilityIdentifier("edit.cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", systemImage: "checkmark") {
                    focus = nil
                    if edit.requiresConfirmation { confirming = true } else { save(confirmed: false) }
                }.disabled(!canSave)
                .labelStyle(.iconOnly)
                .accessibilityIdentifier("edit.save")
            }
            ToolbarItem(placement: .keyboard) { Button("Done") { focus = nil }.workoutSystemSurface() }
        }
        .alert("Discard unsaved edits?", isPresented: $discarding) {
            Button("Keep editing", role: .cancel) {}
            Button("Discard edits", role: .destructive) { dismiss() }
        }
        .alert("Review program changes", isPresented: $confirming) {
            Button("Keep editing", role: .cancel) {}
            Button("Save changes") { save(confirmed: true) }
        } message: {
            Text(reviewMessage)
        }
    }

    private var displacement: String {
        edit.displaced.map { entry in
            let role = entry.status == .next ? "queued" : "current"
            return "\(titles(entry)) (\(role) \(entry.type.rawValue)) will become inactive."
        }.joined(separator: "\n")
    }

    private var reviewMessage: String {
        var lines = [String]()
        if !displacement.isEmpty { lines.append(displacement) }
        if let weeks = edit.weeks, weeks < edit.initialWeeks {
            lines.append("Shorten from \(edit.initialWeeks) to \(weeks) weeks. Unlogged plans and their manual goals in later weeks will be removed.")
        }
        if edit.removedDays > 0 {
            lines.append("Remove \(edit.removedDays) \(edit.removedDays == 1 ? "day" : "days") from the schedule.")
        }
        if edit.archivedExercises > 0 {
            lines.append("Archive \(edit.archivedExercises) \(edit.archivedExercises == 1 ? "exercise" : "exercises").")
        }
        lines.append("Past workouts and logged sets stay in history.")
        return lines.joined(separator: "\n\n")
    }

    private func save(confirmed: Bool) {
        guard canSave else { return }
        var value = edit
        value.addTag(tag)
        let submitted = value
        model.save(edit: .programStructure) { tx, stamp in
            try tx.saveProgramEdit(submitted, confirmed: confirmed, stamp)
        }
    }

    private var savedTags: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(edit.tags.enumerated()), id: \.offset) { _, key in
                let text = key.string ?? "Imported tag"
                Button {
                    edit.removeTag(key)
                } label: {
                    HStack {
                        Text(text).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Image(systemName: "xmark.circle")
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove tag, \(text)")
            }
        }
    }

    private var tagEntry: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                WorkoutField(label: "New tag", id: "edit.tag", prompt: "New tag", text: $tag, focus: $focus)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.done).onSubmit(addTag)
                Button("Add tag", systemImage: "plus", action: addTag)
                    .labelStyle(.iconOnly)
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary, expand: false))
                    .disabled(pendingTag == nil || !tagFits)
                    .accessibilityIdentifier("edit.tag.add")
            }
            if !tagFits {
                Text("Use up to \(Limits.tags) tags with up to \(Limits.tag) characters each.")
                    .font(.footnote).foregroundStyle(theme.bad)
            } else if let text = pendingTag?.string {
                Text("Save as “\(text)”").font(.footnote).foregroundStyle(theme.dim)
            } else {
                Text("Filter your program list by tag.").font(.footnote).foregroundStyle(theme.dim)
            }
        }
    }

    private func addTag() {
        guard tagFits, pendingTag != nil else { return }
        edit.addTag(tag)
        tag = ""
    }

    @ViewBuilder private var dayList: some View {
        let visible = edit.days.filter { !$0.removed }
        Section {
            Text("Days").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(visible) { day in
                let name = day.name.isEmpty ? "New day" : day.name
                let detail = edit.type == .mobility ? "Mobility" : day.type.rawValue.capitalized
                let count = day.exercises.count
                ReorderRow(name: name, id: "edit.day.\(day.id.string ?? name)", first: visible.first?.id == day.id,
                           last: visible.last?.id == day.id, move: { moveDay(day.id, by: $0) }) {
                    Button {
                        focus = nil
                        dayID = day.id
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(name).font(.headline)
                                Text("\(detail) · \(count) \(count == 1 ? "exercise" : "exercises")")
                                    .font(.subheadline).foregroundStyle(theme.dim)
                                if !day.valid { Text("Check name or notes").font(.footnote).foregroundStyle(theme.bad) }
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").foregroundStyle(theme.dim)
                        }
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Edit \(name)")
                    .accessibilityIdentifier("edit.day.\(day.id.string ?? name)")
                }
            }
            .onMove { source, destination in
                var ordered = visible
                ordered.move(fromOffsets: source, toOffset: destination)
                var iterator = ordered.makeIterator()
                for index in edit.days.indices where !edit.days[index].removed {
                    if let day = iterator.next() { edit.days[index] = day }
                }
            }
            Button("Add day", systemImage: "plus") {
                focus = nil
                edit.addDay()
                dayID = edit.days.last?.id
            }
            .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small))
            .accessibilityIdentifier("edit.addDay")
        } footer: {
            if !visible.allSatisfy(\.valid) { Text("Check the marked days before saving.").foregroundStyle(theme.bad) }
        }.listRowBackground(theme.panel)
        let removed = edit.days.filter { $0.removed && !$0.isNew }
        if !removed.isEmpty {
            ThemedSection("Removed days") {
                ForEach(removed) { day in
                    Button("Restore \(day.name)", systemImage: "arrow.uturn.backward") {
                        if let i = edit.days.firstIndex(where: { $0.id == day.id }) { edit.days[i].removed = false }
                    }
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small))
                    .accessibilityIdentifier("edit.restoreDay.\(day.id.string ?? day.name)")
                }
            }.listRowBackground(theme.panel)
        }
    }

    private func moveDay(_ id: RecordKey, by offset: Int) {
        let visible = edit.days.indices.filter { !edit.days[$0].removed }
        guard let index = visible.firstIndex(where: { edit.days[$0].id == id }),
              visible.indices.contains(index + offset) else { return }
        edit.days.swapAt(visible[index], visible[index + offset])
    }
}
