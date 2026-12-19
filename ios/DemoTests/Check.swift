import Foundation
import simd

private struct Reference: Decodable {
    struct Frame: Decodable {
        let progress: Float
        let joints, parts: [[Float]]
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
        var frames = 0, parts = 0, lines = 0
        for (name, entry) in catalog.demos.sorted(by: { $0.key < $1.key }) {
            let scene = try catalog.load(entry, from: archive)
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
}
