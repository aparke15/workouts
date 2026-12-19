import Metal
import SwiftUI

// Test host for a disposable project export. No changes to the app shell or how-to.
@main
struct DemoHost: App {
    @Environment(\.scenePhase) private var phase
    @State private var holdBackground = false
    @State private var key = ProcessInfo.processInfo.environment["DEMO_KEY"] ?? ""
    @State private var light = ProcessInfo.processInfo.environment["DEMO_LIGHT"] == "1"
    private let guarded = TrainingDebug.checkOfflineLaunch()

    var body: some Scene {
        WindowGroup {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(key.capitalized).font(.title.bold())
                    ExerciseDemoPlayer(catalogKey: key)
                        .environment(\.scenePhase, holdBackground ? .background : phase)
                    if holdBackground {
                        Button("Return to active phase") { holdBackground = false }
                    }
                    Text("Instructions").font(.headline).accessibilityIdentifier("instructions")
                    HStack {
                        Button("Switch exercise") { key = "plank" }
                        Button("Switch theme") { light.toggle() }
                    }
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                    if key == "atlas check" {
                        Text(Self.checkAtlas() ? "Atlas matches" : "Atlas mismatch")
                    }
                }.padding()
            }
            .preferredColorScheme(light ? .light : .dark)
            // Keep the player backgrounded after Home until XCTest can inspect it.
            .onChange(of: phase) {
                if phase == .background && ProcessInfo.processInfo.environment["DEMO_HOLD"] == "1" {
                    holdBackground = true
                }
            }
            .accessibilityIdentifier(guarded ? "offline" : "unguarded")
        }
    }

    // Interior points of the chest, biceps and outer quad projected into
    // the web atlas. Read the actual Metal bytes with the same row order as UVs.
    static func checkAtlas() -> Bool {
        guard let device = MTLCreateSystemDefaultDevice() else { return false }
        let samples = [("chest",448,211), ("biceps",384,1085), ("quads",455,1709)]
        for light in [true,false] {
            for (muscle,_,_) in samples {
                guard let atlas = try? DemoAtlas.texture(device: device, muscles: [muscle], light: light)
                else { return false }
                for (group,x,y) in samples {
                    var pixel = SIMD4<UInt8>()
                    atlas.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(x,y,1,1), mipmapLevel: 0)
                    guard (Int(pixel.y) - Int(pixel.x) > 40) == (muscle == group) else { return false }
                }
            }
        }
        return true
    }
}
