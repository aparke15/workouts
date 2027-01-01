import SwiftUI
import WorkoutDomain

/// Opens a guide through the nearest `exerciseGuides()`. The editor or workout stays as it is.
struct ExerciseGuideButton: View {
    let name: String
    let identifier: String
    var compact = false
    var fullRow = false
    @Environment(TrainingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    @Environment(\.shownGuide) private var shown

    var body: some View {
        if let guide = ExerciseGuide.find(name, in: model.library) {
            Button {
                shown.wrappedValue = guide
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "book")
                    if !compact { Text("How to") }
                }
                .foregroundStyle(theme.ink)
                .frame(minWidth: 45, minHeight: 45)
                .frame(maxWidth: fullRow ? .infinity : nil, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("How to do \(guide.entry.name)")
            .accessibilityHint("Opens exercise instructions")
            .accessibilityIdentifier(identifier)
        }
    }
}

extension EnvironmentValues {
    @Entry fileprivate var shownGuide = Binding<ExerciseGuide?>.constant(nil)
}

extension View {
    /// Shows the guides that buttons inside ask for. A sheet with such buttons needs its own.
    /// Keep it outside any list. On iOS 26, a sheet attached to a list row starts over when an
    /// alert above it closes.
    func exerciseGuides() -> some View { modifier(ExerciseGuides()) }
}

private struct ExerciseGuides: ViewModifier {
    @State private var guide: ExerciseGuide?

    func body(content: Content) -> some View {
        content
            .environment(\.shownGuide, $guide)
            .sheet(item: $guide) { ExerciseGuideView(guide: $0).workoutSheet() }
    }
}

private struct ExerciseGuideView: View {
    let guide: ExerciseGuide
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.workoutTheme) private var theme
    @State private var confirmSearch = false
    @State private var searchFailed = false

    private var muscles: String {
        let main = guide.entry.mainMuscles
        let others = guide.entry.muscles.dropFirst(main.count)
        if main.isEmpty { return others.joined(separator: ", ") }
        let primary = "Mainly " + main.joined(separator: ", ")
        return others.isEmpty ? primary : primary + " · Also " + others.joined(separator: ", ")
    }

    var body: some View {
        VStack(spacing: 0) {
            // Keep the instructions clear of the sheet controls at every scroll offset.
            HStack {
                Text("How to").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small, expand: false))
                    .accessibilityIdentifier("guide.done")
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
            List {
                Group {
                    Text(guide.entry.name)
                        .font(.title.bold())
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("guide.name")
                    if guide.entry.pending {
                        Text("Waiting for review. Only you see it.").font(.subheadline).foregroundStyle(theme.dim)
                            .accessibilityIdentifier("guide.pending")
                    }
                    instructions("Set up", id: "setup", lines: guide.setup)
                    instructions("Do it", id: "steps", lines: guide.steps, numbered: true)
                    if let key = guide.catalogKey { ExerciseDemoPlayer(catalogKey: key) }
                    instructions("Cues", id: "cues", lines: guide.cues)
                    instructions("Mistakes", id: "mistakes", lines: guide.mistakes)
                    if !guide.entry.muscles.isEmpty {
                        WorkoutCard {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Works").font(.headline).accessibilityAddTraits(.isHeader)
                                Text(muscles).accessibilityIdentifier("guide.muscles")
                            }
                        }
                    }
                    if let url = guide.demoSearchURL, url.scheme == "https", url.host != nil {
                        search(url)
                    }
                    Text("General guidance. Your trainer’s notes come first.")
                        .font(.footnote).foregroundStyle(theme.dim)
                        .accessibilityIdentifier("guide.notice")
                    if guide.entry.canReport { ReportProblemLink(about: guide.entry) }
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(theme.base)
                .listRowSeparator(.hidden)
            }
            .environment(\.defaultMinListRowHeight, 0)
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .background(theme.base)
    }

    @ViewBuilder
    private func instructions(_ title: String, id: String, lines: [String], numbered: Bool = false) -> some View {
        if !lines.isEmpty {
            Group {
                Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("guide.\(id)")
                ForEach(lines.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        if numbered {
                            Text("\(index + 1).")
                                .fontWeight(.semibold).monospacedDigit().foregroundStyle(theme.dim)
                        } else {
                            Image(systemName: "circle.fill")
                                .font(.caption2).imageScale(.small).foregroundStyle(theme.dim)
                        }
                        Text(lines[index]).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isStaticText)
                    .accessibilityLabel(numbered ? "Step \(index + 1). \(lines[index])" : lines[index])
                    .accessibilityIdentifier("guide.\(id).\(index)")
                }
            }
        }
    }

    private func search(_ url: URL) -> some View {
        Button("Search for a demo", systemImage: "arrow.up.right.square") {
            confirmSearch = true
        }
        .buttonStyle(WorkoutButtonStyle(variant: .secondary))
        .accessibilityIdentifier("guide.search")
        .accessibilityHint("Asks before opening an external search")
        .alert("Open an external search?", isPresented: $confirmSearch) {
            Button("Cancel", role: .cancel) {}
            Button("Open search") {
                openURL(url) { accepted in searchFailed = !accepted }
            }
        } message: {
            Text("Searching for \(guide.entry.name) on \(url.host ?? "an external site") requires an internet connection.")
        }
        .alert("Couldn’t open the search", isPresented: $searchFailed) {
            Button("OK") {}
        }
    }
}
