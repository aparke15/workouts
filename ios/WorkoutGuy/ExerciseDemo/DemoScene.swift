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
        /// Where a movement that plays once shows its key pose, from 0 to 1.
        let preview: Double?
    }
    let actor, contours: Slice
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
        let drawing = try PropertyListDecoder().decode([DemoContour].self, from: contours.read(file))
        return try DemoScene(track: track, actor: read(actor), props: props, contours: drawing)
    }
}

/// A drawn muscle outline on the trunk, arm or leg chart, from exerciseContours.ts.
struct DemoContour: Decodable, Sendable {
    let muscle: String
    let row: Int
    let stroke: Double
    /// Pairs of 32-bit coordinates within the chart.
    let points: Data
}

struct DemoTrack: Decodable, Sendable {
    struct Attachment: Decodable, Sendable {
        let prop: String
        let joint: String?
        let offset: SIMD3<Float>
        let rotation: SIMD4<Float>?
        /// Turns a handle within a fixed grip.
        let swivel: [SIMD4<Float>]?
    }
    enum Side: Int, Decodable, Sendable { case left = -1, right = 1 }

    let version, durationMs: Int
    let loop: Bool?
    let view: SIMD4<Float>
    /// Camera angles in degrees: above horizontal, and from the front in the 3/4 view.
    let elevation, azimuth: Float?
    let muscles: [String]
    /// A drawn region within a broader muscle group, shown instead of it.
    let focus: String?
    /// Only for one-sided exercises. Some muscles can still work on both sides.
    let workingSide: Side?
    let bilateral: [String]?
    let openHands: [Side]?
    /// Version 4, instead of openHands. Each is a side, the first sample with
    /// that hand open, and the sample at which it is closed again.
    let openSpans: [SIMD3<Int>]?
    let fixtures: [DemoFixture]?
    let attachments: [Attachment]
    let root: [SIMD3<Float>]
    let rotations: [String: [SIMD4<Float>]]

    var shownMuscles: [String] { focus.map { [$0] } ?? muscles }

    /// Match views() in exerciseViewer.tsx. Keep the working side nearest the camera.
    var angles: DemoAngles {
        func has(_ groups: String...) -> Bool { !Set(groups).isDisjoint(with: shownMuscles) }
        let fromBehind = has("upper back", "lower back", "traps", "lats", "calves")
            || attachments.contains { $0.prop == "press-frame" }
            || (has("hamstrings") && has("glutes"))
        return DemoAngles(side: Double(workingSide?.rawValue ?? 1),
                          oblique: Double(azimuth ?? (fromBehind ? 135 : 45)) * .pi / 180,
                          rise: elevation.map { 4 * tan($0 * .pi / 180) } ?? 0.61)
    }
}

struct DemoAngles: Sendable {
    let side, oblique: Double
    /// Camera height above the figure's center, from 4 m away.
    let rise: Float
}

struct DemoModel: Decodable, Sendable {
    struct Mesh: Decodable, Sendable {
        let vertices, indices: Data
        /// Replacement vertices for a flat hand, each after its 32-bit index.
        let openLeft, openRight: Data?

        func vertices(openHands sides: [DemoTrack.Side]) throws -> Data {
            var result = vertices
            for side in sides {
                guard let patch = side == .left ? openLeft : openRight, patch.count % 28 == 0
                else { throw DemoFailure.unavailable }
                for start in stride(from: patch.startIndex, to: patch.endIndex, by: 28) {
                    let index = patch[start..<start+4].reversed().reduce(0) { $0 << 8 | Int($1) }
                    guard (index + 1) * 24 <= result.count else { throw DemoFailure.unavailable }
                    let place = result.startIndex + index * 24
                    result.replaceSubrange(place..<place+24, with: patch[start+4..<start+28])
                }
            }
            return result
        }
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
        let offset: SIMD3<Float>
        let rotation: simd_quatf
        let swivel: [simd_quatf]?
    }

    struct Pose {
        /// The hands that are open.
        let hands: [DemoTrack.Side]
        let joints: [simd_float4x4]
        let palette: [SIMD4<Float>]
        let parts: [[simd_float4x4]]
        let lines: [Line]
        let solids: [DemoSolid]
        let cords: [DemoCord]
    }

    struct Line {
        let a, b: SIMD3<Float>
        let radius: Float
    }

    let track: DemoTrack
    let actor: DemoModel
    let props: [String: DemoModel]
    let contours: [DemoContour]
    let instances: [Instance]
    /// The open hands at each sample, or a single entry if they never change.
    let hands: [[DemoTrack.Side]]
    private let swivels: [[simd_quatf]?]
    private let samples: [[simd_quatf]?]
    var loops: Bool { track.loop != false }

    init(track: DemoTrack, actor: DemoModel, props: [String: DemoModel], contours: [DemoContour]) throws {
        let joints = actor.nodes.compactMap(\.name)
        guard [2,3,4].contains(track.version), track.durationMs > 0, track.view.w > 0, !track.root.isEmpty,
              actor.nodes.count == 17, actor.nodes.first?.name == "pelvis", actor.meshes.count == 1,
              actor.nodes.allSatisfy({ $0.inverse != nil && $0.translation != nil }),
              Set(track.rotations.keys).isSubset(of: joints),
              track.rotations.values.allSatisfy({ $0.count == track.root.count }),
              track.attachments.allSatisfy({ $0.swivel.map { $0.count == track.root.count } ?? true }),
              track.fixtures?.allSatisfy({ $0.valid(samples: track.root.count, joints: joints) }) ?? true
        else { throw DemoFailure.unavailable }
        self.track = track
        self.actor = actor
        self.props = props
        self.contours = contours
        if let spans = track.openSpans {
            for span in spans {
                guard abs(span.x) == 1, span.y >= 0, span.y < span.z, span.z <= track.root.count
                else { throw DemoFailure.unavailable }
            }
            hands = track.root.indices.map { i in
                [DemoTrack.Side.left, .right].filter { side in
                    spans.contains { $0.x == side.rawValue && $0.y <= i && i < $0.z }
                }
            }
        } else {
            hands = [track.openHands ?? []]
        }
        func unit(_ values: [SIMD4<Float>]) -> [simd_quatf] { values.map { simd_quatf(vector: $0).normalized } }
        swivels = (track.fixtures ?? []).map { $0.swivel.map(unit) }
        samples = actor.nodes.map { node in
            track.rotations[node.name ?? ""].map(unit)
        }
        instances = try track.attachments.map { item in
            let joint = actor.nodes.firstIndex { $0.name == item.joint }
            guard props[item.prop] != nil, item.joint == nil || joint != nil else { throw DemoFailure.unavailable }
            return Instance(prop: item.prop, joint: joint, offset: item.offset,
                            rotation: simd_quatf(vector: item.rotation ?? SIMD4(0,0,0,1)), swivel: item.swivel.map(unit))
        }
    }

    func pose(_ progress: Float) -> Pose {
        let phase = loops ? progress.truncatingRemainder(dividingBy: 1) : min(1, progress)
        let count = track.root.count
        let frame = phase * Float(loops ? count : count - 1)
        let i = min(Int(frame), count - 1)
        let j = loops ? (i + 1) % count : min(i + 1, count - 1)
        let t = frame - floor(frame)
        // Match exerciseHands.ts. Each sample keeps its shape until the next
        // one. Allow for rounding just below a whole sample.
        let shape = hands[Int(frame + 0.001) % hands.count]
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
            let rotation = item.swivel.map { simd_slerp($0[i], $0[j], t) } ?? item.rotation
            return props[item.prop]!.transforms(at: phase, attachedTo: base * transform(item.offset, rotation))
        }
        var solids = [DemoSolid]()
        var cords = [DemoCord]()
        func place(_ anchor: DemoFixture.Anchor) -> SIMD3<Float> {
            if let path = anchor.path { return simd_mix(path[i], path[j], SIMD3(repeating: t)) * 0.001 }
            guard let joint = anchor.joint, let index = actor.nodes.firstIndex(where: { $0.name == joint })
            else { return anchor.point! }
            return (joints[index] * SIMD4(anchor.point!, 1)).xyz
        }
        for (part, turns) in zip(track.fixtures ?? [], swivels) {
            let a = place(part.a)
            var center = a, scale: SIMD3<Float>, rotation: simd_quatf
            if let end = part.b, let radius = part.radius {
                let b = place(end)
                if let via = part.via {
                    cords.append(DemoCord(finish: part.finish, knots: [a] + via.map(place) + [b], radius: radius))
                    continue
                }
                let length = simd_distance(a, b)
                center = (a + b) / 2
                scale = [radius, length, radius]
                let along = length > 0 ? SIMD3<Double>(b - a) / Double(length) : .zero
                rotation = simd_quatf(vector: SIMD4<Float>(shortestTurn(from: [0,1,0], to: along).vector))
            } else {
                scale = part.size!
                rotation = turns.map { simd_slerp($0[i], $0[j], t) } ?? simd_quatf(vector: part.rotation ?? SIMD4(0,0,0,1))
            }
            solids.append(DemoSolid(shape: part.shape, finish: part.finish,
                                    model: transform(center, rotation) * simd_float4x4(diagonal: SIMD4(scale, 1))))
        }
        return Pose(hands: shape, joints: joints, palette: palette, parts: parts, lines: cables(parts), solids: solids, cords: cords)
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
