import SwiftUI
import WorkoutDomain
import WorkoutStore

struct TimersView: View {
    @Environment(TrainingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    @Environment(\.dynamicTypeSize) private var size
    let library: TimerLibrary

    var body: some View {
        if let active = library.running {
            IntervalRunner(title: active.title, timer: active.timeline, run: active.clock, standalone: true) { command, at in
                model.timers(.run(command), reviewing: library, at: at)
            }
        } else if let editing = model.timerEditor {
            TimerForm(library: library, initial: editing)
        } else {
            list
        }
    }

    private func edit(_ draft: TimerDraft) {
        model.timerNotice = nil
        model.timerEditor = draft
        // Without a new ID, iOS 18 can open the form with the name and times of the timer just closed.
        model.timerScreenID = UUID()
    }

    private var list: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Back", systemImage: "chevron.left") { model.timers(close: true) }
                    .buttonStyle(WorkoutButtonStyle(variant: .ghost, size: .small, expand: false))
                    .accessibilityIdentifier("timers.back")
                Spacer()
            }.padding(.horizontal, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Timers").font(.title.bold()).accessibilityAddTraits(.isHeader)
                    if let deleted = library.deleted {
                        Text("\(deleted.name) deleted")
                        Button("Undo delete") { model.timers(.undoDelete, reviewing: library) }
                            .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                    } else if let notice = model.timerNotice { Text(notice) }
                    Text("Quick start").font(.headline).accessibilityAddTraits(.isHeader)
                    let presets = size.isAccessibilitySize
                        ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                    presets {
                        ForEach(TimerPreset.allCases.filter { $0 != .hiit }, id: \.self) { preset in
                            Button { edit(TimerDraft(preset)) } label: {
                                VStack(spacing: 6) {
                                    Text(preset.rawValue).font(.headline)
                                    Text(IntervalTimer(preset.timer)?.describe(preset.timer) ?? "")
                                        .font(.caption).foregroundStyle(theme.dim)
                                }
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(8)
                                .frame(maxWidth: .infinity, minHeight: 84)
                                .background(theme.panel, in: RoundedRectangle(cornerRadius: 14))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("timers.\(preset.rawValue)")
                        }
                    }
                    Text("Your timers").font(.headline).accessibilityAddTraits(.isHeader)
                    if library.saved.isEmpty {
                        Text("Name a timer and save it to start it again here.").foregroundStyle(theme.dim)
                    }
                    LazyVStack(alignment: .leading) {
                        ForEach(library.saved, id: \.id) { item in
                            HStack {
                                Button { edit(item) } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.name).font(.headline)
                                        Text(IntervalTimer(item.timer)?.describe(item.timer) ?? "").foregroundStyle(theme.dim)
                                    }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                }.accessibilityLabel("Edit \(item.name)")
                                Button {
                                    model.timers(.start(item, fromEditor: false), reviewing: library)
                                } label: {
                                    Image(systemName: "play.fill").frame(minWidth: 44, minHeight: 44)
                                }.accessibilityLabel("Start \(item.name)")
                            }.buttonStyle(.borderless)
                        }
                    }
                    Button(TimerPreset.hiit.rawValue, systemImage: "plus") { edit(TimerDraft(.hiit)) }
                        .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                        .accessibilityIdentifier("timers.\(TimerPreset.hiit.rawValue)")
                    Divider().padding(.vertical, 4)
                    Text("Get-ready countdown").font(.headline).accessibilityAddTraits(.isHeader)
                    Group {
                        Picker("Get ready", selection: Binding(get: { library.countdown }, set: { seconds in
                            model.timers(.countdown(seconds), reviewing: library)
                        })) {
                            ForEach(IntervalTimer.countdownOptions, id: \.self) { seconds in
                                Text(seconds == 0 ? "Off" : "\(seconds)s").tag(seconds)
                            }
                        }.pickerStyle(.segmented)

                        Text("Applies to timers and timed sets. Rest starts immediately.").font(.footnote).foregroundStyle(theme.dim)
                    }
                }.padding()
            }
        }
    }
}

private struct TimerForm: View {
    @Environment(TrainingModel.self) private var model
    let library: TimerLibrary
    let initial: TimerDraft
    @State private var name: String
    @State private var draft: IntervalDraft
    @State private var deleting = false

    init(library: TimerLibrary, initial: TimerDraft) {
        self.library = library
        self.initial = initial
        _name = State(initialValue: initial.name)
        _draft = State(initialValue: IntervalDraft(initial.timer))
    }

    private var current: TimerDraft? {
        guard let value = draft.value, name.utf16.count <= Limits.name else { return nil }
        var result = initial
        result.name = name
        result.timer = value
        return result
    }

    var body: some View {
        let canSave = current != nil && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(spacing: 0) {
            HStack {
                Button("Back to timers") { model.timerEditor = nil; model.timerNotice = nil }
                    .buttonStyle(WorkoutButtonStyle(variant: .ghost, size: .small))
                Button(initial.isCopy ? "Save as copy" : initial.id == nil ? "Save timer" : "Save changes") {
                    if let current { model.timers(.save(current), reviewing: library) }
                }
                .disabled(!canSave)
                .buttonStyle(CreationButtonStyle())
            }.padding(.horizontal)
            ThemedForm {
                if initial.isCopy {
                    Text("The saved timer changed or was deleted. Save this draft as a separate copy or go back to discard it.")
                }
                if let notice = model.timerNotice, name == initial.name, draft.value == initial.timer {
                    Text(notice)
                }
                Button {
                    if let current { model.timers(.start(current, fromEditor: true), reviewing: library) }
                } label: {
                    WorkoutActionLabel(title: "Start timer", icon: "play.fill")
                }
                .buttonStyle(WorkoutButtonStyle(variant: .primary))
                .disabled(current == nil)
                TextField("Timer name", text: $name).editsOnTap()
                if name.utf16.count > Limits.name { Text("Use up to \(Limits.name) characters.").foregroundStyle(.themeBad) }
                IntervalEditor(draft: $draft)
                if let id = initial.id {
                    Button("Delete timer", role: .destructive) { deleting = true }
                        .buttonStyle(WorkoutButtonStyle(variant: .danger))
                        .alert("Delete \(initial.name)?", isPresented: $deleting) {
                            Button("Delete", role: .destructive) { model.timers(.delete(id), reviewing: library) }
                            Button("Cancel", role: .cancel) {}
                        }
                }
            }
            .environment(\.editMode, .constant(.active))
            .toolbar { ToolbarItem(placement: .keyboard) { DismissKeyboard() } }
        }
    }
}
