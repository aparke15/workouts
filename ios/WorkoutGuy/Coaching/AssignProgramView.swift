import SwiftUI
import WorkoutDomain
import WorkoutSync

/// Trainer, on their own programs: copy one to clients (web AssignProgram).
/// Each client gets their own copy in their space. Nothing on this phone changes.
struct AssignProgramView: View {
    @Environment(CoachingModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workoutTheme) private var theme
    @State private var programs: [Choice] = []
    @State private var clients: [CoachingSpace] = []
    @State private var program: RecordKey?
    @State private var name = ""
    @State private var chosen = Set<String>()
    @State private var keepWeights = true
    @State private var mode = AssignMode.next
    @State private var result: AssignResult?
    @State private var sending = false
    @State private var unconfirmed = false
    @State private var loaded = false

    private struct Choice: Identifiable {
        let id: RecordKey
        let name: String
    }

    var body: some View {
        NavigationStack {
            ThemedForm {
                if loaded && programs.isEmpty {
                    Text("Make a program first, then assign it here.").accessibilityIdentifier("assign.none")
                }
                ThemedSection("Program") {
                    Picker("Program", selection: $program) {
                        ForEach(programs) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .accessibilityIdentifier("assign.program")
                    TextField("Name for the copy", text: $name).accessibilityIdentifier("assign.name").editsOnTap()
                    Toggle("Keep weights", isOn: $keepWeights).accessibilityIdentifier("assign.keepWeights")
                }
                Section {
                    Picker("When", selection: $mode) {
                        Text("Make it current").tag(AssignMode.activate)
                        Text("Queue after current").tag(AssignMode.next)
                        Text("Add without starting").tag(AssignMode.inactive)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    .accessibilityIdentifier("assign.mode")
                } header: {
                    Text("When").foregroundStyle(.themeDim)
                } footer: {
                    Text(modeFooter).foregroundStyle(.themeDim)
                }
                ThemedSection("Clients") {
                    if loaded && clients.isEmpty { Text("No clients yet.") }
                    ForEach(clients) { client in
                        Toggle(isOn: Binding(get: { chosen.contains(client.id) },
                                             set: { if $0 { chosen.insert(client.id) } else { chosen.remove(client.id) } })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(client.name)
                                if let current = current(client) {
                                    Text("current: \(current)").font(.footnote).foregroundStyle(theme.dim)
                                } else if client.awaitingClient {
                                    Text("hasn’t joined yet").font(.footnote).foregroundStyle(theme.dim)
                                }
                            }
                        }
                        .accessibilityIdentifier("assign.client.\(client.id)")
                    }
                }
                if let result { outcome(result) }
                if unconfirmed {
                    Text("Couldn’t confirm that. Send again to check. Nobody gets a second copy.")
                        .foregroundStyle(theme.bad)
                        .accessibilityIdentifier("assign.unconfirmed")
                }
            }
            .disabled(sending)
            .navigationTitle("Assign")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(result == nil ? "Cancel" : "Done") { dismiss() }
                        .disabled(sending)
                        .accessibilityIdentifier("assign.close")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") { send() }
                        .disabled(sending || program == nil || chosen.isEmpty || ProgramCopyName(name) == nil)
                        .accessibilityIdentifier("assign.send")
                }
            }
            .overlay { if sending { ProgressView("sending").accessibilityIdentifier("assign.sending") } }
        }
        .interactiveDismissDisabled(sending)
        .task {
            programs = await model.assignablePrograms().map { Choice(id: $0.id, name: $0.name) }
            clients = await model.assignableClients()
            program = programs.first?.id
            name = programs.first?.name ?? ""
            loaded = true
        }
        .onChange(of: program) { _, id in
            if let match = programs.first(where: { $0.id == id }) { name = match.name }
        }
    }

    private var modeFooter: String {
        switch mode {
        case .activate: "Replaces what each client is doing now. Their old program stays, not started."
        case .next: "Starts when their current program ends. With nothing current, it starts now."
        case .inactive: "Added to their programs to start later."
        }
    }

    private func current(_ client: CoachingSpace) -> String? {
        let names = model.cards.first { $0.id == client.id }?.summary?.active.map(\.name) ?? []
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    @ViewBuilder
    private func outcome(_ result: AssignResult) -> some View {
        ThemedSection("Sent") {
            ForEach(result.ok, id: \.self) { id in
                Label("\(clientName(id))\(result.promoted.contains(id) ? " — started now, nothing was current" : "")",
                      systemImage: "checkmark.circle")
            }
            ForEach(result.failed, id: \.space) { failure in
                Label("\(clientName(failure.space)): \(failure.error.message)", systemImage: "xmark.octagon")
                    .foregroundStyle(theme.bad)
            }
        }
        .accessibilityIdentifier("assign.result")
    }

    private func clientName(_ id: String) -> String { clients.first { $0.id == id }?.name ?? "client" }

    private func send() {
        guard !sending, let program, !chosen.isEmpty else { return }
        let order = clients.map(\.id).filter(chosen.contains)
        sending = true
        Task {
            result = await model.assign(program, to: order, name: name, keepWeights: keepWeights, mode: mode)
            if let result { chosen = Set(result.retryClients) }
            unconfirmed = result == nil
            sending = false
        }
    }
}
