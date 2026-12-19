import SwiftUI

// Test host for a disposable project export. No changes to the app shell or how-to.
@main
struct DemoHost: App {
    @State private var key = ProcessInfo.processInfo.environment["DEMO_KEY"] ?? ""
    @State private var light = ProcessInfo.processInfo.environment["DEMO_LIGHT"] == "1"
    private let guarded = TrainingDebug.checkOfflineLaunch()

    var body: some Scene {
        WindowGroup {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(key.capitalized).font(.title.bold())
                    ExerciseDemoPlayer(catalogKey: key)
                    Text("Instructions").font(.headline).accessibilityIdentifier("instructions")
                    HStack {
                        Button("Switch exercise") { key = "plank" }
                        Button("Switch theme") { light.toggle() }
                    }
                    .buttonStyle(.bordered)
                }.padding()
            }
            .preferredColorScheme(light ? .light : .dark)
            .accessibilityIdentifier(guarded ? "offline" : "unguarded")
        }
    }
}
