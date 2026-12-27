import Metal
import SwiftUI
import WorkoutDomain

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
                        Text(Self.checkPalette() ? "Palette matches" : "Palette mismatch")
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
        guard let device = MTLCreateSystemDefaultDevice(), let contours else { return false }
        let samples = [("chest",448,211), ("biceps",384,1085), ("quads",455,1709)]
        for light in [true,false] {
            for (muscle,_,_) in samples {
                guard let atlas = try? DemoAtlas.texture(device: device, contours: contours, muscles: [muscle],
                                                          palette: .init(light ? .paper : .midnight))
                else { return false }
                for (group,x,y) in samples {
                    var pixel = SIMD4<UInt8>()
                    atlas.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(x,y,1,1), mipmapLevel: 0)
                    guard (Int(pixel.y) - Int(pixel.x) > 40) == (muscle == group) else { return false }
                }
            }
        }
        // One-sided work keeps the shared drawing neutral and marks it for the
        // shader. Muscles listed for both sides keep their accent.
        guard let atlas = try? DemoAtlas.texture(device: device, contours: contours, muscles: samples.map(\.0),
                                                 oneSided: true, bilateral: ["chest"], palette: .init(.midnight))
        else { return false }
        return samples.allSatisfy { muscle, x, y in
            var pixel = SIMD4<UInt8>()
            atlas.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(x,y,1,1), mipmapLevel: 0)
            let accent = Int(pixel.y) - Int(pixel.x) > 40
            return muscle == "chest" ? accent && pixel.w == 255 : !accent && pixel.w == 0
        }
    }

    static var contours: [DemoContour]? {
        guard let catalog = DemoCatalog.bundled, let entry = catalog.demos["bench press"],
              let url = Bundle.main.url(forResource: "demo-media", withExtension: "bin") else { return nil }
        return try? catalog.load(entry, from: url).contours
    }

    // Plum is dark, like Midnight, and its accent is pink. The atlas follows
    // the chosen palette, not only the appearance, so the active muscle is
    // Plum's accent and the others are Plum's line color.
    static func checkPalette() -> Bool {
        guard let device = MTLCreateSystemDefaultDevice(), let plum = BuiltInTheme.named("plum"), let contours else { return false }
        let palette = DemoAtlas.Palette(WorkoutTheme(ResolvedTheme(plum)))
        guard palette != DemoAtlas.Palette(.midnight),
              let atlas = try? DemoAtlas.texture(device: device, contours: contours, muscles: ["chest"], palette: palette)
        else { return false }
        func painted(_ x: Int, _ y: Int, _ color: Int) -> Bool {
            var pixel = SIMD4<UInt8>()
            atlas.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(x,y,1,1), mipmapLevel: 0)
            let want = [(color >> 16) & 255, (color >> 8) & 255, color & 255]
            return zip([pixel.x, pixel.y, pixel.z], want).allSatisfy { abs(Int($0) - $1) <= 2 }
        }
        return painted(448, 211, plum.tokens.hit) && painted(384, 1085, plum.tokens.line)
            && painted(455, 1709, plum.tokens.line)
    }
}
