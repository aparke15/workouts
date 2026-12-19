import MetalKit
import SwiftUI

/// GPU resources live only as long as the opted-in player. No independent
/// render loop. Redraw on pose, view size, or appearance changes.
final class DemoRenderer {
    private struct Mesh {
        let vertices, indices: MTLBuffer
        let count: Int

        init(_ mesh: DemoModel.Mesh, _ device: MTLDevice) throws {
            func buffer(_ data: Data) throws -> MTLBuffer {
                guard !data.isEmpty, let result = data.withUnsafeBytes({
                    device.makeBuffer(bytes: $0.baseAddress!, length: data.count)
                }) else { throw DemoFailure.unavailable }
                return result
            }
            vertices = try buffer(mesh.vertices)
            indices = try buffer(mesh.indices)
            count = mesh.indices.count / 2
        }
    }
    private struct Camera {
        let view: simd_float4x4
        let eye: SIMD4<Float>

        init(view: SIMD4<Float>, yaw: Float) {
            let back = simd_normalize(SIMD3<Float>(4*sin(yaw), 0.61, 4*cos(yaw)))
            let right = simd_normalize(simd_cross([0,1,0], back))
            let up = simd_cross(back, right)
            let center = view.xyz
            func row(_ axis: SIMD3<Float>, _ offset: Float = 0) -> SIMD4<Float> {
                SIMD4(axis, offset - simd_dot(center, axis))
            }
            self.view = simd_float4x4(rows: [
                row(right / view.w), row(up / view.w), row(-back / 11.9, (sqrt(16 + 0.61*0.61)-0.1)/11.9),
                [0,0,0,1]
            ])
            eye = SIMD4(back,1)
        }
    }

    let scene: DemoScene
    let device: MTLDevice
    let samples: Int
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let depth: MTLDepthStencilState
    private let athlete: Mesh
    private let equipment: [[Mesh?]]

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
        desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        desc.depthAttachmentPixelFormat = .depth32Float
        samples = device.supportsTextureSampleCount(4) ? 4 : 1
        desc.rasterSampleCount = samples
        pipeline = try device.makeRenderPipelineState(descriptor: desc)
        let test = MTLDepthStencilDescriptor()
        test.depthCompareFunction = .less
        test.isDepthWriteEnabled = true
        guard let depth = device.makeDepthStencilState(descriptor: test) else { throw DemoFailure.unavailable }
        self.depth = depth
        athlete = try Mesh(scene.actor.meshes[0], device)
        let meshes = try scene.props.mapValues { prop in
            let all = try prop.meshes.map { try Mesh($0, device) }
            return prop.nodes.map { $0.mesh.map { all[$0] } }
        }
        equipment = scene.instances.map { meshes[$0.prop]! }
    }

    @MainActor func draw(_ view: MTKView, atlas: MTLTexture, light: Bool, progress: Float, yaw: Float,
                         failed: @escaping @MainActor @Sendable () -> Void) throws {
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return }
        guard let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass)
        else { throw DemoFailure.unavailable }
        var camera = Camera(view: scene.track.view, yaw: yaw)
        let pose = scene.pose(progress)
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&camera, length: MemoryLayout<Camera>.stride, index: 1)
        encoder.setFragmentBytes(&camera, length: MemoryLayout<Camera>.stride, index: 1)
        encoder.setFragmentTexture(atlas, index: 0)
        pose.palette.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 3) }
        struct Item {
            let model: simd_float4x4
            let style: SIMD4<Float>
        }
        func item(_ matrix: simd_float4x4, color: SIMD3<Float>, mode: Float) {
            var value = Item(model: matrix, style: SIMD4(color,mode))
            encoder.setVertexBytes(&value, length: MemoryLayout<Item>.stride, index: 2)
        }
        func drawMesh(_ mesh: Mesh) {
            encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.count, indexType: .uint16,
                                          indexBuffer: mesh.indices, indexBufferOffset: 0)
        }
        // Transparent contact shadow underneath the opaque geometry.
        let frame = scene.track.view
        var floor = simd_float4x4(diagonal: [frame.w*0.8,1,frame.w*0.8,1])
        floor.columns.3 = [frame.x,-0.002,frame.z,1]
        item(floor, color: light ? [0.658,0.658,0.68] : [0.051,0.051,0.051], mode: 3)
        encoder.setVertexBuffer(athlete.vertices, offset: 0, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.setDepthStencilState(depth)
        item(matrix_identity_float4x4, color: SIMD3(repeating: light ? 0.78 : 1), mode: 0)
        drawMesh(athlete)
        for (group, matrices) in zip(equipment, pose.parts) {
            for (mesh, matrix) in zip(group, matrices) {
                guard let mesh else { continue }
                item(matrix, color: .one, mode: 1)
                drawMesh(mesh)
            }
        }
        for line in pose.lines {
            let delta = line.b - line.a
            guard simd_length_squared(delta) > 1e-10 else { continue }
            var model = simd_float4x4(simd_quatf(from: [0,1,0], to: simd_normalize(delta)))
            model.columns.3 = SIMD4((line.a + line.b) / 2,1)
            model *= simd_float4x4(diagonal: [line.radius,simd_length(delta),line.radius,1])
            item(model, color: line.radius == 0.014 ? [0.087,0.098,0.122] : [0.292,0.319,0.352], mode: 2)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 18)
        }
        encoder.endEncoding()
        buffer.addCompletedHandler { result in
            if result.status == .error { Task { @MainActor in failed() } }
        }
        buffer.present(drawable)
        buffer.commit()
    }
}

struct DemoSurface: UIViewRepresentable {
    let renderer: DemoRenderer
    let atlas: MTLTexture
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
        init(_ surface: DemoSurface) { self.surface = surface }
        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { view.setNeedsDisplay() }
        func draw(in view: MTKView) {
            do {
                try surface.renderer.draw(view, atlas: surface.atlas, light: surface.light,
                                          progress: surface.progress, yaw: surface.yaw, failed: surface.failed)
            } catch {
                Task { @MainActor [failed = surface.failed] in failed() }
            }
        }
    }
}
