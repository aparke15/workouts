import Foundation
import simd

private struct References: Decodable {
    let demos: [String: Reference]
    let hands: [String: [[Int]]]
}

private struct Reference: Decodable {
    struct Frame: Decodable {
        let progress: Float
        /// Key of the figure's vertices in References.hands.
        let hands: String
        let joints, skin, parts: [[Float]]
        let lines: [[[Float]]]
        let solids, cords: [[Float]]
    }
    let frames: [Frame]
    let variant: String?
    let preview: Double?
    let rise: Float
    let angles: [Double]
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
        let web = try JSONDecoder().decode(References.self, from: Data(contentsOf: URL(filePath: CommandLine.arguments[1])))
        let refs = web.demos
        precondition(refs.count == 807 && Set(refs.keys) == Set(catalog.demos.keys))
        try checkFailure(catalog, archive)
        var frames = 0, parts = 0, lines = 0, solids = 0, cords = 0
        var hands = [[DemoTrack.Side]: String]()
        var changes = 0
        for (name, entry) in catalog.demos.sorted(by: { $0.key < $1.key }) {
            let scene = try catalog.load(entry, from: archive)
            let ref = refs[name]!
            checkPlayback(scene.track, preview: entry.preview)
            precondition(ref.preview == entry.preview, name)
            let angles = scene.track.angles
            precondition(abs(angles.rise - ref.rise) < 0.0001, "Camera mismatch: \(name)")
            for (angle, expected) in zip(DemoPlayback.Angle.allCases, ref.angles) {
                precondition(abs(angle.radians(angles) - expected) < 0.0001, "Angle mismatch: \(name)")
            }
            if scene.track.openSpans != nil {
                changes += 1
                precondition(scene.track.version == 4 && Set(ref.frames.map(\.hands)).count > 1, name)
            }
            precondition(ref.loop == scene.loops && ref.variant == entry.variant && ref.duration == scene.track.durationMs)
            precondition(ref.view == scene.track.view && ref.muscles == scene.track.shownMuscles)
            for frame in ref.frames {
                let pose = scene.pose(frame.progress)
                precondition(pose.joints.count == 17 && frame.joints.count == 17)
                let at = "\(name) at \(frame.progress)"
                // Compare each shape once. After that the web must use the same vertices for it.
                let sides = pose.hands.sorted { $0.rawValue < $1.rawValue }
                if hands[sides] == nil {
                    checkHands(try scene.actor.meshes[0].vertices(openHands: sides), web.hands[frame.hands]!)
                    hands[sides] = frame.hands
                }
                precondition(hands[sides] == frame.hands, "Hand shape mismatch: \(at)")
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
                precondition(pose.solids.count == frame.solids.count && pose.cords.count == frame.cords.count, at)
                for (solid, expected) in zip(pose.solids, frame.solids) {
                    precondition(matches(values(solid.model), expected), "Fixture mismatch: \(solid.shape) \(at)")
                }
                for (cord, expected) in zip(pose.cords, frame.cords) {
                    let points = cord.vertices.flatMap { [$0.position.x, $0.position.y, $0.position.z] }
                    precondition(matches(points, expected), "Cord mismatch: \(at)")
                }
                solids += pose.solids.count
                cords += pose.cords.count
                frames += 1
            }
        }
        precondition(Set(hands.values).count == hands.count && changes > 0)
        print("Matched \(refs.count) demos, \(frames) poses, \(frames * 17) joints, \(parts) equipment meshes, \(lines) cable segments, "
            + "\(solids) fixtures, \(cords) cords, \(hands.count) hand shapes, "
            + "\(changes) demos with changing hands")
    }

    private static func checkHands(_ data: Data, _ expected: [[Int]]) {
        let count = data.count / 24
        precondition(expected[0].count == count * 3 && expected[1].count == count * 3)
        data.withUnsafeBytes { bytes in
            for i in 0..<count {
                for lane in 0..<3 {
                    let position = bytes.loadUnaligned(fromByteOffset: i*24 + lane*2, as: Int16.self)
                    let normal = bytes.loadUnaligned(fromByteOffset: i*24 + 8 + lane, as: Int8.self)
                    precondition(abs(Int(position) - expected[0][i*3+lane]) <= 1, "Hand mismatch: vertex \(i)")
                    precondition(abs(Int(normal) - expected[1][i*3+lane]) <= 1, "Hand normal mismatch: vertex \(i)")
                }
            }
        }
    }

    private static func checkPlayback(_ track: DemoTrack, preview: Double?) {
        let loops = track.loop != false
        let side = track.angles.side
        var state = DemoPlayback(track: track, preview: preview, reduced: true)
        precondition(!state.playing && !state.needsFrames && state.progress == (loops ? 0.25 : preview ?? 1))
        state.orbit(.side, reduced: true)
        precondition(!state.needsFrames && state.yaw == side * .pi/2)
        state.toggle()
        // A movement that plays once starts from its setup, not the key pose.
        precondition(state.playing && state.progress == (loops ? 0.25 : 0))
        state = DemoPlayback(track: track, preview: preview, reduced: true)
        state.orbit(.side, reduced: true)
        state.seek(0.5)
        state.tick(2)
        precondition(!state.playing && state.progress == 0.5)
        // Resume from a chosen position.
        state.toggle()
        precondition(state.playing && state.progress == 0.5)
        state.seek(0.5)
        state.drag(side * 0.25)
        precondition(state.yaw == 0 && state.angle == nil)
        state.orbit(.back, reduced: false)
        precondition(state.needsFrames)
        state.reduceMotion()
        precondition(!state.needsFrames && abs(state.yaw) == .pi)
        state = DemoPlayback(track: track, preview: preview, reduced: false)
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
