import Foundation
import simd

private struct Reference: Decodable {
    struct Frame: Decodable {
        let progress: Float
        let joints, skin, parts: [[Float]]
        let lines: [[[Float]]]
    }
    let frames: [Frame]
    let variant: String?
    let loop: Bool
    let muscles: [String]
    let view: SIMD4<Float>
    let duration: Int
}

private func values(_ m: simd_float4x4) -> [Float] {
    (0..<4).flatMap { col in (0..<4).map { m[col][$0] } }
}

private func matches(_ a: [Float], _ b: [Float]) -> Bool {
    a.count == b.count && zip(a,b).allSatisfy { abs($0 - $1) < 0.0001 }
}

@main enum Check {
    static func main() throws {
        let path = URL(filePath: "ios/WorkoutGuy/ExerciseDemo")
        let archive = path.appending(path: "demo-media.bin")
        let catalog = try JSONDecoder().decode(DemoCatalog.self, from: Data(contentsOf: path.appending(path: "demo-index.json")))
        let refs = try JSONDecoder().decode([String: Reference].self, from: Data(contentsOf: URL(filePath: CommandLine.arguments[1])))
        precondition(refs.count == 64 && Set(refs.keys) == Set(catalog.demos.keys))
        try checkFailure(catalog, archive)
        var frames = 0, parts = 0, lines = 0
        for (name, entry) in catalog.demos.sorted(by: { $0.key < $1.key }) {
            let scene = try catalog.load(entry, from: archive)
            checkPlayback(scene.track)
            let ref = refs[name]!
            precondition(ref.loop == scene.loops && ref.variant == entry.variant && ref.duration == scene.track.durationMs)
            precondition(ref.view == scene.track.view && ref.muscles == scene.track.muscles)
            for frame in ref.frames {
                let pose = scene.pose(frame.progress)
                precondition(pose.joints.count == 17 && frame.joints.count == 17)
                let at = "\(name) at \(frame.progress)"
                for (joint, expected) in zip(pose.joints, frame.joints) {
                    precondition(matches(values(joint), expected), "Joint mismatch: \(at)")
                }
                // Convert the exact GPU palette back to affine transforms.
                precondition(frame.skin.count == 17)
                for (index, skin) in frame.skin.enumerated() {
                    let real = simd_quatf(vector: pose.palette[2*index])
                    let dual = simd_quatf(vector: pose.palette[2*index+1])
                    var result = simd_float4x4(real) * simd_float4x4(diagonal: [2,2,2,1])
                    result.columns.3 = SIMD4(2 * (dual * real.conjugate).imag, 1)
                    precondition(matches(values(result), skin), "Skin mismatch: \(at)")
                }
                var expected = frame.parts
                for (item, matrices) in zip(scene.instances, pose.parts) {
                    for (node, matrix) in zip(scene.props[item.prop]!.nodes, matrices) where node.mesh != nil {
                        guard let index = expected.firstIndex(where: { matches(values(matrix), $0) }) else {
                            fatalError("Part mismatch: \(item.prop) \(at)")
                        }
                        expected.remove(at: index)
                        parts += 1
                    }
                }
                precondition(expected.isEmpty && pose.lines.count == frame.lines.count, at)
                for line in pose.lines {
                    let pair = [line.a,line.b].map { [$0.x,$0.y,$0.z] }
                    precondition(frame.lines.contains { matches(pair[0], $0[0]) && matches(pair[1], $0[1]) }, at)
                    lines += 1
                }
                frames += 1
            }
        }
        print("Matched \(refs.count) demos, \(frames) poses, \(frames * 17) joints, \(parts) equipment meshes, \(lines) cable segments")
    }

    private static func checkPlayback(_ track: DemoTrack) {
        let loops = track.loop != false
        var state = DemoPlayback(track: track, reduced: true)
        precondition(!state.playing && !state.needsFrames && state.progress == (loops ? 0.25 : 1))
        state.orbit(.side, reduced: true)
        precondition(!state.needsFrames && state.yaw == .pi/2)
        state.toggle()
        precondition(state.playing && state.progress == (loops ? 0.25 : 0))
        state.seek(0.5)
        state.tick(2)
        precondition(!state.playing && state.progress == 0.5)
        state.drag(0.25)
        precondition(state.yaw == 0 && state.angle == nil)
        state.orbit(.back, reduced: false)
        precondition(state.needsFrames)
        state.reduceMotion()
        precondition(!state.needsFrames && abs(state.yaw) == .pi)
        state = DemoPlayback(track: track, reduced: false)
        state.tick(20)
        precondition(state.playing && abs(state.progress - 0.1 / state.duration) < 0.00001)
        state.seek(0.9999)
        state.toggle()
        state.tick(0.05)
        precondition(loops ? state.playing && state.progress < 0.1 : !state.playing && state.progress == 1)
        state.reduceMotion()
        precondition(!state.needsFrames)
    }

    private static func checkFailure(_ catalog: DemoCatalog, _ archive: URL) throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let entry = catalog.demos["bench press"]!
        var bytes = try Data(contentsOf: archive)
        for offset in [catalog.actor.offset, catalog.hardware["barbell"]!.offset, entry.track.offset] {
            bytes[offset] ^= 1
            try bytes.write(to: file)
            precondition((try? catalog.load(entry, from: file)) == nil)
            bytes[offset] ^= 1
        }
        try bytes.prefix(50).write(to: file)
        precondition((try? catalog.load(entry, from: file)) == nil)
        try bytes.write(to: file)
        _ = try catalog.load(entry, from: file)
    }
}
