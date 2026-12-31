import MetalKit
import SwiftUI

/// GPU resources live only as long as the opted-in player. No independent
/// render loop. Redraw on pose, view size, or appearance changes.
final class DemoRenderer {
    private struct Mesh {
        let vertices, indices: MTLBuffer
        let count: Int

        init(vertices: Data, indices: Data, _ device: MTLDevice) throws {
            self.vertices = try DemoRenderer.buffer(vertices, device)
            self.indices = try DemoRenderer.buffer(indices, device)
            count = indices.count / 2
        }

        /// The same triangles with some vertices moved.
        init(vertices: Data, like other: Mesh, _ device: MTLDevice) throws {
            self.vertices = try DemoRenderer.buffer(vertices, device)
            indices = other.indices
            count = other.count
        }
    }
    private struct Camera {
        let view: simd_float4x4
        let eye: SIMD4<Float>

        init(view: SIMD4<Float>, rise: Float, yaw: Float) {
            let back = simd_normalize(SIMD3<Float>(4*sin(yaw), rise, 4*cos(yaw)))
            let right = simd_normalize(simd_cross([0,1,0], back))
            let up = simd_cross(back, right)
            let center = view.xyz
            func row(_ axis: SIMD3<Float>, _ offset: Float = 0) -> SIMD4<Float> {
                SIMD4(axis, offset - simd_dot(center, axis))
            }
            self.view = simd_float4x4(rows: [
                row(right / view.w), row(up / view.w), row(-back / 11.9, (sqrt(16 + rise*rise)-0.1)/11.9),
                [0,0,0,1]
            ])
            eye = SIMD4(back,1)
        }
    }
    /// Linear colors for the skin's shaded edge and one-sided highlights.
    private struct Paint {
        let base, rim, accent: SIMD4<Float>
    }

    let scene: DemoScene
    let device: MTLDevice
    let samples: Int
    private let queue: MTLCommandQueue
    private let pipeline, solidPipeline, coveragePipeline: MTLRenderPipelineState
    private let depth: MTLDepthStencilState
    /// The figure for each set of open hands in use. Most demos need only one.
    private let athletes: [[DemoTrack.Side]: Mesh]
    private let equipment: [[Mesh?]]
    private let shapes: [DemoFixture.Shape: Mesh]
    private let cordIndices: MTLBuffer?

    init(_ scene: DemoScene) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw DemoFailure.unavailable
        }
        self.scene = scene
        self.device = device
        self.queue = queue
        let library = try device.makeLibrary(source: DemoShaders.source, options: nil)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "demoVertex")
        desc.fragmentFunction = library.makeFunction(name: "demoPixel")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm_srgb
        desc.colorAttachments[0].isBlendingEnabled = true
        // The view composites premultiplied colors, and so do the shaders.
        desc.colorAttachments[0].sourceRGBBlendFactor = .one
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        desc.depthAttachmentPixelFormat = .depth32Float
        samples = device.supportsTextureSampleCount(4) ? 4 : 1
        desc.rasterSampleCount = samples
        pipeline = try device.makeRenderPipelineState(descriptor: desc)
        desc.vertexFunction = library.makeFunction(name: "demoSolid")
        solidPipeline = try device.makeRenderPipelineState(descriptor: desc)
        let cover = MTLRenderPipelineDescriptor()
        cover.vertexFunction = library.makeFunction(name: "demoVertex")
        cover.fragmentFunction = library.makeFunction(name: "demoCoverage")
        cover.colorAttachments[0].pixelFormat = .r8Unorm
        coveragePipeline = try device.makeRenderPipelineState(descriptor: cover)
        let test = MTLDepthStencilDescriptor()
        test.depthCompareFunction = .less
        test.isDepthWriteEnabled = true
        guard let depth = device.makeDepthStencilState(descriptor: test) else { throw DemoFailure.unavailable }
        self.depth = depth
        let body = scene.actor.meshes[0]
        let first = try Mesh(vertices: body.vertices(openHands: scene.hands[0]), indices: body.indices, device)
        var athletes = [scene.hands[0]: first]
        for sides in Set(scene.hands) where athletes[sides] == nil {
            athletes[sides] = try Mesh(vertices: body.vertices(openHands: sides), like: first, device)
        }
        self.athletes = athletes
        let meshes = try scene.props.mapValues { prop in
            let all = try prop.meshes.map { try Mesh(vertices: $0.vertices, indices: $0.indices, device) }
            return prop.nodes.map { $0.mesh.map { all[$0] } }
        }
        equipment = scene.instances.map { meshes[$0.prop]! }
        let fixtures = scene.track.fixtures ?? []
        shapes = try Dictionary(uniqueKeysWithValues: Set(fixtures.filter { $0.via == nil }.map(\.shape)).map { kind in
            let shape = DemoShape(kind)
            return (kind, try Mesh(vertices: Self.bytes(shape.vertices), indices: Self.bytes(shape.indices), device))
        })
        let knots = fixtures.compactMap { $0.via.map { $0.count + 2 } }.max()
        cordIndices = try knots.map {
            try Self.buffer(Self.bytes(DemoShape.grid(rows: 4 * ($0 - 1), sides: DemoCord.sides)), device)
        }
    }

    private static func bytes<T: BitwiseCopyable>(_ values: [T]) -> Data { values.withUnsafeBytes { Data($0) } }

    private static func buffer(_ data: Data, _ device: MTLDevice) throws -> MTLBuffer {
        guard !data.isEmpty, let result = data.withUnsafeBytes({
            device.makeBuffer(bytes: $0.baseAddress!, length: data.count)
        }) else { throw DemoFailure.unavailable }
        return result
    }

    // Linear forms of the web's fixture colors.
    private static func color(_ finish: DemoFixture.Finish) -> SIMD3<Float> {
        let hex = switch finish {
        case .steel: 0x999fa9
        case .frame: 0x646d79
        case .chrome: 0xbac0c8
        case .rubber: 0x494b54
        case .pad: 0x414757
        case .band: 0x55b8c4
        case .rope: 0x8393a8
        case .ball: 0x637f9a
        case .guide: 0x454956
        }
        func linear(_ shift: Int) -> Float {
            let value = Float(hex >> shift & 255) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return [linear(16), linear(8), linear(0)]
    }

    /// A three.js material scatters less light the more metallic it is. Without
    /// this, pale equipment turns white and disappears against a light card.
    private static func matte(_ color: SIMD3<Float>, metalness: Float) -> SIMD3<Float> { color * (1 - metalness) }

    private func makeCoverage(like target: MTLTexture) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: target.width,
                                                            height: target.height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        guard let texture = device.makeTexture(descriptor: desc) else { throw DemoFailure.unavailable }
        return texture
    }

    private struct Item {
        let model: simd_float4x4
        let style: SIMD4<Float>
        // The working side for the figure, or the shine of everything else.
        let detail: SIMD4<Float>
    }

    private static func set(_ encoder: MTLRenderCommandEncoder, _ matrix: simd_float4x4, color: SIMD3<Float>,
                            mode: Float, detail: Float = 0.22) {
        var item = Item(model: matrix, style: SIMD4(color,mode), detail: [detail,0,0,0])
        encoder.setVertexBytes(&item, length: MemoryLayout<Item>.stride, index: 2)
    }

    private static func draw(_ encoder: MTLRenderCommandEncoder, _ mesh: Mesh) {
        encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.count, indexType: .uint16,
                                      indexBuffer: mesh.indices, indexBufferOffset: 0)
    }

    private func drawFigure(_ encoder: MTLRenderCommandEncoder, _ athlete: Mesh, light: Bool) {
        Self.set(encoder, matrix_identity_float4x4, color: SIMD3(repeating: light ? 0.78 : 1), mode: 0,
                 detail: Float(scene.track.workingSide?.rawValue ?? 0))
        Self.draw(encoder, athlete)
    }

    @MainActor func draw(_ view: MTKView, atlas: MTLTexture, coverage: inout MTLTexture?, palette: DemoAtlas.Palette,
                         light: Bool, progress: Float, yaw: Float,
                         failed: @escaping @MainActor @Sendable () -> Void) throws {
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return }
        let target = drawable.texture
        if coverage?.width != target.width || coverage?.height != target.height {
            coverage = try makeCoverage(like: target)
        }
        guard let buffer = queue.makeCommandBuffer() else { throw DemoFailure.unavailable }
        var camera = Camera(view: scene.track.view, rise: scene.track.angles.rise, yaw: yaw)
        let pose = scene.pose(progress)
        let athlete = athletes[pose.hands]!
        func start(_ pass: MTLRenderPassDescriptor, _ pipeline: MTLRenderPipelineState) throws -> MTLRenderCommandEncoder {
            guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { throw DemoFailure.unavailable }
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBytes(&camera, length: MemoryLayout<Camera>.stride, index: 1)
            pose.palette.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 3) }
            return encoder
        }
        // Mark the figure's pixels first, so its shading can keep the drawing
        // clear of the silhouette. No depth or multisampling.
        let outline = MTLRenderPassDescriptor()
        outline.colorAttachments[0].texture = coverage
        outline.colorAttachments[0].loadAction = .clear
        outline.colorAttachments[0].storeAction = .store
        let mask = try start(outline, coveragePipeline)
        drawFigure(mask, athlete, light: light)
        mask.endEncoding()

        let encoder = try start(pass, pipeline)
        var paint = Paint(base: palette.linear(\.raised), rim: palette.linear(\.faint), accent: palette.linear(\.hit))
        encoder.setFragmentBytes(&camera, length: MemoryLayout<Camera>.stride, index: 1)
        encoder.setFragmentBytes(&paint, length: MemoryLayout<Paint>.stride, index: 2)
        encoder.setFragmentTexture(atlas, index: 0)
        encoder.setFragmentTexture(coverage, index: 1)
        // Transparent contact shadow underneath the opaque geometry.
        let frame = scene.track.view
        var floor = simd_float4x4(diagonal: [frame.w*0.8,1,frame.w*0.8,1])
        floor.columns.3 = [frame.x,-0.002,frame.z,1]
        Self.set(encoder, floor, color: palette.linear(\.line).xyz, mode: 3)
        encoder.setVertexBuffer(athlete.vertices, offset: 0, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.setDepthStencilState(depth)
        drawFigure(encoder, athlete, light: light)
        for (group, matrices) in zip(equipment, pose.parts) {
            for (mesh, matrix) in zip(group, matrices) {
                guard let mesh else { continue }
                Self.set(encoder, matrix, color: Self.matte(.one, metalness: 0.24), mode: 1)
                Self.draw(encoder, mesh)
            }
        }
        for line in pose.lines {
            let delta = line.b - line.a
            guard simd_length_squared(delta) > 1e-10 else { continue }
            var model = simd_float4x4(simd_quatf(from: [0,1,0], to: simd_normalize(delta)))
            model.columns.3 = SIMD4((line.a + line.b) / 2,1)
            model *= simd_float4x4(diagonal: [line.radius,simd_length(delta),line.radius,1])
            Self.set(encoder, model, color: line.radius == 0.014 ? [0.087,0.098,0.122]
                     : Self.matte([0.292,0.319,0.352], metalness: 0.3), mode: 2)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 18)
        }
        try drawFixtures(encoder, pose)
        encoder.endEncoding()
        buffer.addCompletedHandler { result in
            if result.status == .error { Task { @MainActor in failed() } }
        }
        buffer.present(drawable)
        buffer.commit()
    }

    private func drawFixtures(_ encoder: MTLRenderCommandEncoder, _ pose: DemoScene.Pose) throws {
        guard !pose.solids.isEmpty || !pose.cords.isEmpty else { return }
        encoder.setRenderPipelineState(solidPipeline)
        func style(_ finish: DemoFixture.Finish, _ model: simd_float4x4) {
            let metal = finish == .chrome || finish == .steel
            Self.set(encoder, model, color: Self.matte(Self.color(finish), metalness: metal ? 0.26 : 0.05),
                     mode: 2, detail: metal ? 0.22 : 0.06)
        }
        for solid in pose.solids {
            guard let mesh = shapes[solid.shape] else { continue }
            style(solid.finish, solid.model)
            Self.draw(encoder, mesh)
        }
        guard let cordIndices else { return }
        for cord in pose.cords {
            // Too many vertices for inline bytes. The command buffer keeps
            // each frame's copy alive until the GPU has drawn it.
            let vertices = try Self.buffer(Self.bytes(cord.vertices), device)
            let rows = cord.vertices.count / (DemoCord.sides + 1) - 1
            style(cord.finish, matrix_identity_float4x4)
            encoder.setVertexBuffer(vertices, offset: 0, index: 0)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: rows * DemoCord.sides * 6, indexType: .uint16,
                                          indexBuffer: cordIndices, indexBufferOffset: 0)
        }
    }
}

struct DemoSurface: UIViewRepresentable {
    let renderer: DemoRenderer
    let atlas: MTLTexture
    let palette: DemoAtlas.Palette
    let light: Bool
    let progress, yaw: Float
    let failed: @MainActor @Sendable () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.depthStencilPixelFormat = .depth32Float
        view.sampleCount = renderer.samples
        view.clearColor = MTLClearColorMake(0,0,0,0)
        view.isOpaque = false
        view.isUserInteractionEnabled = false
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        context.coordinator.surface = self
        view.setNeedsDisplay()
    }

    @MainActor final class Coordinator: NSObject, MTKViewDelegate {
        var surface: DemoSurface
        private var coverage: MTLTexture?
        init(_ surface: DemoSurface) { self.surface = surface }
        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { view.setNeedsDisplay() }
        func draw(in view: MTKView) {
            do {
                try surface.renderer.draw(view, atlas: surface.atlas, coverage: &coverage, palette: surface.palette,
                                          light: surface.light, progress: surface.progress, yaw: surface.yaw, failed: surface.failed)
            } catch {
                Task { @MainActor [failed = surface.failed] in failed() }
            }
        }
    }
}
