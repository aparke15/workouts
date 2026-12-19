import CryptoKit
import Foundation
import simd

enum DemoFailure: Error { case unavailable }

/// The small index is sufficient to decide whether to offer Play. Never use
/// exercise text as a filename or guess matches for shared or custom names.
struct DemoCatalog: Decodable, Sendable {
    struct Slice: Decodable, Sendable {
        let offset, count: Int
        let digest: String

        func read(_ file: FileHandle) throws -> Data {
            guard offset >= 0, (1...1_000_000).contains(count) else { throw DemoFailure.unavailable }
            try file.seek(toOffset: UInt64(offset))
            guard let data = try file.read(upToCount: count), data.count == count,
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest
            else { throw DemoFailure.unavailable }
            return data
        }
    }

    struct Entry: Decodable, Sendable {
        let variant: String?
        let props: [String]
        let track: Slice
    }
    let actor: Slice
    let hardware: [String: Slice]
    let demos: [String: Entry]

    static let bundled: Self? = {
        guard let url = Bundle.main.url(forResource: "demo-index", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }()

    func load(_ entry: Entry, from url: URL) throws -> DemoScene {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try (entry.track.read(file) as NSData).decompressed(using: .zlib)
        let track = try JSONDecoder().decode(DemoTrack.self, from: data as Data)
        func read(_ slice: Slice) throws -> DemoModel {
            try PropertyListDecoder().decode(DemoModel.self, from: slice.read(file))
        }
        var props = [String: DemoModel]()
        for name in entry.props {
            guard let slice = hardware[name] else { throw DemoFailure.unavailable }
            props[name] = try read(slice)
        }
        return try DemoScene(track: track, actor: read(actor), props: props)
    }
}

struct DemoTrack: Decodable, Sendable {
    struct Attachment: Decodable, Sendable {
        let prop: String
        let joint: String?
        let offset: SIMD3<Float>
        let rotation: SIMD4<Float>?
    }
    let version, durationMs: Int
    let loop: Bool?
    let view: SIMD4<Float>
    let muscles: [String]
    let attachments: [Attachment]
    let root: [SIMD3<Float>]
    let rotations: [String: [SIMD4<Float>]]
}

struct DemoModel: Decodable, Sendable {
    struct Mesh: Decodable, Sendable {
        let vertices, indices: Data
    }
    struct Node: Decodable, Sendable {
        let name: String?
        let parent: Int
        let mesh: Int?
        let translation, scale, inverse: SIMD3<Float>?
        let rotation: SIMD4<Float>?
    }
    struct Channel: Decodable, Sendable {
        enum Path: String, Decodable { case rotation, translation, scale }
        let node: Int
        let path: Path
        let times: [Float]
        let samples: [SIMD4<Float>]

        func sample(_ time: Float) -> SIMD4<Float> {
            guard let j = times.firstIndex(where: { $0 > time }) else { return samples[samples.count - 1] }
            if j == 0 { return samples[0] }
            let t = (time - times[j-1]) / (times[j] - times[j-1])
            if path == .rotation {
                return simd_slerp(simd_quatf(vector: samples[j-1]), simd_quatf(vector: samples[j]), t).vector
            }
            return simd_mix(samples[j-1], samples[j], SIMD4(repeating: t))
        }
    }
    let nodes: [Node]
    let meshes: [Mesh]
    let channels: [Channel]

    func transforms(at phase: Float, attachedTo base: simd_float4x4) -> [simd_float4x4] {
        let time = phase * (channels.compactMap { $0.times.last }.max() ?? 0)
        var result = [simd_float4x4]()
        for (i, node) in nodes.enumerated() {
            var translation = node.translation ?? .zero
            var rotation = node.rotation ?? SIMD4<Float>(0,0,0,1)
            var scale = node.scale ?? SIMD3<Float>(repeating: 1)
            for channel in channels where channel.node == i {
                let value = channel.sample(time)
                switch channel.path {
                case .rotation: rotation = value
                case .translation: translation = value.xyz
                case .scale: scale = value.xyz
                }
            }
            let matrix = transform(translation, simd_quatf(vector: rotation))
            result.append((node.parent < 0 ? base : result[node.parent]) * matrix * simd_float4x4(diagonal: SIMD4(scale, 1)))
        }
        return result
    }
}

extension SIMD4 where Scalar == Float {
    var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}

private func transform(_ position: SIMD3<Float>, _ rotation: simd_quatf) -> simd_float4x4 {
    var result = simd_float4x4(rotation.normalized)
    result.columns.3 = SIMD4(position, 1)
    return result
}

struct DemoScene: Sendable {
    struct Instance: Sendable {
        let prop: String
        let joint: Int?
        let offset: simd_float4x4
    }

    struct Pose {
        let joints: [simd_float4x4]
        let palette: [SIMD4<Float>]
        let parts: [[simd_float4x4]]
        let lines: [Line]
    }

    struct Line {
        let a, b: SIMD3<Float>
        let radius: Float
    }

    let track: DemoTrack
    let actor: DemoModel
    let props: [String: DemoModel]
    let instances: [Instance]
    private let samples: [[simd_quatf]?]
    var loops: Bool { track.loop != false }

    init(track: DemoTrack, actor: DemoModel, props: [String: DemoModel]) throws {
        guard track.version == 2, track.durationMs > 0, track.view.w > 0, !track.root.isEmpty,
              actor.nodes.count == 17, actor.nodes.first?.name == "pelvis", actor.meshes.count == 1,
              actor.nodes.allSatisfy({ $0.inverse != nil && $0.translation != nil }),
              Set(track.rotations.keys).isSubset(of: actor.nodes.compactMap(\.name)),
              track.rotations.values.allSatisfy({ $0.count == track.root.count })
        else { throw DemoFailure.unavailable }
        self.track = track
        self.actor = actor
        self.props = props
        samples = actor.nodes.map { node in
            track.rotations[node.name ?? ""]?.map { simd_quatf(vector: $0).normalized }
        }
        instances = try track.attachments.map { item in
            let joint = actor.nodes.firstIndex { $0.name == item.joint }
            guard props[item.prop] != nil, item.joint == nil || joint != nil else { throw DemoFailure.unavailable }
            return Instance(prop: item.prop, joint: joint,
                offset: transform(item.offset, simd_quatf(vector: item.rotation ?? SIMD4(0,0,0,1))))
        }
    }

    func pose(_ progress: Float) -> Pose {
        let phase = loops ? progress.truncatingRemainder(dividingBy: 1) : min(1, progress)
        let count = track.root.count
        let frame = phase * Float(loops ? count : count - 1)
        let i = min(Int(frame), count - 1)
        let j = loops ? (i + 1) % count : min(i + 1, count - 1)
        let t = frame - floor(frame)
        var joints = [simd_float4x4]()
        var palette = [SIMD4<Float>]()
        for (index, bone) in actor.nodes.enumerated() {
            var position = bone.translation!
            if index == 0 {
                position += simd_mix(track.root[i], track.root[j], SIMD3(repeating: t)) * 0.0001
            }
            let rotation = samples[index].map { simd_slerp($0[i], $0[j], t) } ?? simd_quatf()
            let parent = bone.parent < 0 ? matrix_identity_float4x4 : joints[bone.parent]
            let world = parent * transform(position, rotation)
            joints.append(world)
            // The bind matrix scales positions by two. Keep that decode in the
            // vertex shader and convert only the rigid part to a dual quaternion.
            let q = simd_quatf(world).normalized
            let translation = (world * SIMD4(bone.inverse!, 1)).xyz
            palette += [q.vector, (simd_quatf(real: 0, imag: translation * 0.5) * q).vector]
        }
        let parts = instances.map { item in
            let base = item.joint.map { joints[$0] } ?? matrix_identity_float4x4
            return props[item.prop]!.transforms(at: phase, attachedTo: base * item.offset)
        }
        return Pose(joints: joints, palette: palette, parts: parts, lines: cables(parts))
    }

    // Read sockets after interpolation. Two 38 cm rope strands meet at a
    // sliding junction, while a rigid bar has a single socket.
    private func cables(_ parts: [[simd_float4x4]]) -> [Line] {
        func sockets(_ name: String) -> [SIMD3<Float>] {
            instances.indices.filter { instances[$0].prop == name }.map { parts[$0][0].columns.3.xyz }
        }
        guard let anchor = sockets("cable-pulley").first else { return [] }
        if let bar = sockets("cable-bar").first { return [Line(a: anchor, b: bar, radius: 0.006)] }
        let grips = sockets("rope-grip")
        guard grips.count == 2 else { return [] }
        let mid = (grips[0] + grips[1]) / 2
        let reach = sqrt(max(0, 0.38 * 0.38 - simd_distance_squared(grips[0], grips[1]) / 4))
        let axis = simd_normalize(anchor - mid)
        let socket = mid + axis * reach
        return [Line(a: anchor, b: socket, radius: 0.006), Line(a: socket, b: socket + axis * 0.044, radius: 0.023)]
            + grips.map { Line(a: socket, b: $0, radius: 0.014) }
    }
}
