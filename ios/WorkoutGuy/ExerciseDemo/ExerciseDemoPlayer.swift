import Metal
import SwiftUI

/// Pass the canonical library key. The surrounding how-to owns its text and
/// remains usable for unknown exercises and when rendering is unavailable.
struct ExerciseDemoPlayer: View {
    let catalogKey: String

    var body: some View {
        if let catalog = DemoCatalog.bundled, let entry = catalog.demos[catalogKey] {
            DemoLoader(key: catalogKey, catalog: catalog, entry: entry).id(catalogKey)
        }
    }
}

private struct DemoLoader: View {
    let key: String
    let catalog: DemoCatalog
    let entry: DemoCatalog.Entry
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.workoutTheme) private var theme
    @State private var requested = false
    @State private var failed = false
    @State private var renderer: DemoRenderer?

    private var label: String {
        entry.variant.map { "\(key) (\($0)) demo" } ?? "\(key) demo"
    }

    nonisolated static func prepare(_ catalog: DemoCatalog, _ entry: DemoCatalog.Entry) async throws -> sending DemoRenderer {
        guard let url = Bundle.main.url(forResource: "demo-media", withExtension: "bin") else {
            throw DemoFailure.unavailable
        }
        let scene = try catalog.load(entry, from: url)
        try Task.checkCancellation()
        return try DemoRenderer(scene)
    }

    var body: some View {
        if let renderer {
            DemoControls(renderer: renderer, label: label, variant: entry.variant,
                         playback: DemoPlayback(track: renderer.scene.track, preview: entry.preview, reduced: reduced)) {
                if self.renderer === renderer {
                    self.renderer = nil
                    failed = true
                    requested = false
                }
            }
        } else if requested {
            ProgressView("Loading demo…")
                .task {
                    do {
                        let ready = try await Self.prepare(catalog, entry)
                        try Task.checkCancellation()
                        renderer = ready
                    } catch {
                        if !Task.isCancelled {
                            failed = true
                            requested = false
                        }
                    }
                }
        } else {
            VStack(spacing: 8) {
                if failed {
                    Text("Couldn’t load the demo. You can still read the instructions.")
                        .foregroundStyle(theme.dim)
                }
                let play = entry.variant.map { "Play demo · " + $0 } ?? "Play demo"
                Button(failed ? "Retry demo" : play, systemImage: failed ? "arrow.clockwise" : "play.fill") {
                    requested = true
                }
                .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                .accessibilityIdentifier(failed ? "demo.retry" : "demo.play")
            }
        }
    }
}

private struct DemoControls: View {
    let renderer: DemoRenderer
    let label: String
    let variant: String?
    @State var playback: DemoPlayback
    let failed: @MainActor @Sendable () -> Void
    @Environment(\.workoutTheme) private var theme
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.colorScheme) private var scheme
    @State private var atlas: MTLTexture?
    @State private var visible = true

    private var caption: String {
        ([variant.map { "Shown with " + $0 } ?? "Illustrated demo"] + renderer.scene.track.shownMuscles)
            .joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { proxy in
                if let atlas {
                    DemoSurface(renderer: renderer, atlas: atlas, palette: DemoAtlas.Palette(theme), light: scheme == .light,
                                progress: Float(playback.progress), yaw: Float(playback.yaw), failed: failed)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(label)
                        .accessibilityAddTraits(.isImage)
                        .accessibilityIdentifier("demo.figure")
                        .angleProbe(playback.yaw)
                        .contentShape(Rectangle())
                        // On iOS 18, scrollingEndsPresses() would end a DragGesture as soon as the finger drifts.
                        .gesture(SidewaysDrag { _, distance in
                            if proxy.size.width > 0 { playback.drag(distance / proxy.size.width) }
                        })
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
            // Repaint the figure when the theme's colors change, including a
            // change between two themes of the same appearance. The previous
            // atlas stays on screen until the new one is ready, and playback
            // is not touched.
            .task(id: DemoAtlas.Palette(theme)) {
                do {
                    atlas = try DemoAtlas.texture(device: renderer.device, scene: renderer.scene,
                                                  palette: DemoAtlas.Palette(theme))
                } catch { failed() }
            }

            let stack = size.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
            stack {
                Button(playback.playing ? "Pause" : "Play", systemImage: playback.playing ? "pause.fill" : "play.fill") {
                    playback.toggle()
                }
                .buttonStyle(WorkoutButtonStyle(variant: .secondary, expand: size.isAccessibilitySize))
                .accessibilityLabel(playback.playing ? "Pause demo" : "Resume demo")
                .accessibilityIdentifier("demo.toggle")
                Slider(value: Binding(get: { playback.progress }, set: { playback.seek($0) }), in: 0...1,
                       onEditingChanged: { editing in if editing { playback.seek(playback.progress) } })
                    .frame(minHeight: 44).tint(theme.hit)
                    .accessibilityLabel("Demo position")
                    .accessibilityIdentifier("demo.position")
            }
            let columns = size >= .xxLarge ? 2 : 4
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: columns)) {
                ForEach(DemoPlayback.Angle.allCases, id: \.self) { angle in
                    let selected = playback.angle == angle
                    Button(angle.rawValue) { playback.orbit(angle, reduced: reduced) }
                        .buttonStyle(WorkoutButtonStyle(variant: selected ? .primary : .secondary, size: .small))
                        .accessibilityLabel(angle == .threeQuarter ? "Three-quarter view" : angle.rawValue + " view")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("demo.angle." + (angle == .threeQuarter ? "quarter" : angle.rawValue.lowercased()))
                }
            }
            Text(caption).font(.subheadline.bold())
            Text("Drag to rotate or choose a view.").font(.subheadline).foregroundStyle(theme.dim)
        }
        .padding(10)
        .background(theme.base, in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(theme.line))
        .onChange(of: reduced) { if reduced { playback.reduceMotion() } }
        .task(id: playback.needsFrames && visible && phase == .active && atlas != nil) {
            guard playback.needsFrames && visible && phase == .active && atlas != nil else { return }
            var last = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                let now = ProcessInfo.processInfo.systemUptime
                playback.tick(now - last)
                last = now
            }
        }
    }
}

private extension View {
    /// UI tests read the figure's angle in degrees (launch argument -themeProbe, Debug only).
    @ViewBuilder func angleProbe(_ yaw: Double) -> some View {
        #if DEBUG
        if ThemeDebug.probing { accessibilityValue("\(Int((yaw * 180 / .pi).rounded()))") } else { self }
        #else
        self
        #endif
    }
}
