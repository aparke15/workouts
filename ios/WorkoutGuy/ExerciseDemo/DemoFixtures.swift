import simd

/// Stations, bands and balls drawn from a few shared shapes, as in
/// exerciseFixtures.ts. Tracks before version 3 have none.
struct DemoFixture: Decodable, Sendable {
    enum Shape: String, Decodable, CaseIterable { case tube, box, ball, ring, dome }
    enum Finish: String, Decodable { case steel, frame, chrome, rubber, pad, band, rope, ball, guide }

    /// Fixed in the room, carried by a joint, or on its own sampled path in millimetres.
    struct Anchor: Decodable, Sendable {
        let point: SIMD3<Float>?
        let joint: String?
        let path: [SIMD3<Float>]?
    }
    let shape: Shape
    let finish: Finish
    let a: Anchor
    // Tubes only. Sampled knots bend the tube into a rope or band.
    let b: Anchor?
    let via: [Anchor]?
    let radius: Float?
    // Every other shape.
    let size: SIMD3<Float>?
    let rotation: SIMD4<Float>?
    let swivel: [SIMD4<Float>]?

    func valid(samples: Int, joints: [String]) -> Bool {
        let placed = ([a, b].compactMap { $0 } + (via ?? [])).allSatisfy { anchor in
            if let path = anchor.path { return anchor.point == nil && path.count == samples }
            return anchor.point != nil && (anchor.joint.map(joints.contains) ?? true)
        }
        let shaped = shape == .tube ? b != nil && radius != nil : b == nil && via == nil && size != nil
        return placed && shaped && (swivel.map { $0.count == samples } ?? true)
    }
}

struct DemoSolid: Sendable {
    let shape: DemoFixture.Shape
    let finish: DemoFixture.Finish
    let model: simd_float4x4
}

/// Vertex layout of the generated shapes and cords. Match Solid in DemoShaders.
struct DemoVertex: Sendable {
    let position, normal: SIMD4<Float>

    init(_ position: SIMD3<Float>, _ normal: SIMD3<Float>) {
        self.position = SIMD4(position, 1)
        self.normal = SIMD4(normal, 0)
    }
}

struct DemoCord: Sendable {
    static let sides = 9
    let finish: DemoFixture.Finish
    let vertices: [DemoVertex]

    /// Bend a single continuous tube through the knots, with the curve and
    /// cross-sections of exerciseFixtures.ts.
    init(finish: DemoFixture.Finish, knots: [SIMD3<Float>], radius: Float) {
        self.finish = finish
        // The tangent is a difference across a very short step. Use Double.
        let curve = Curve(knots: knots.map { SIMD3<Double>($0) })
        let rows = 4 * (knots.count - 1)
        var result = [DemoVertex]()
        var previous = SIMD3<Double>(0, -1, 0), right = SIMD3<Double>(1, 0, 0)
        for row in 0...rows {
            let t = Double(row) / Double(rows)
            let center = curve.point(t)
            // Carry the cross-section around bends so it never pinches.
            let along = curve.tangent(t).map { -$0 } ?? previous
            right = shortestTurn(from: previous, to: along).act(right)
            let forward = simd_cross(right, along)
            previous = along
            for side in 0...Self.sides {
                let angle = Double(side) * 2 * .pi / Double(Self.sides)
                let normal = sin(angle) * right + cos(angle) * forward
                result.append(DemoVertex(SIMD3<Float>(center + Double(radius) * normal), SIMD3<Float>(normal)))
            }
        }
        vertices = result
    }

    // CatmullRomCurve3 in three.js: open, with centripetal spacing.
    private struct Curve {
        let knots: [SIMD3<Double>]

        func point(_ t: Double) -> SIMD3<Double> {
            let count = knots.count
            let position = Double(count - 1) * t
            let i = min(Int(position), count - 2)
            let weight = position - Double(i)
            let b = knots[i], c = knots[i+1]
            let a = i > 0 ? knots[i-1] : 2 * knots[0] - knots[1]
            let d = i + 2 < count ? knots[i+2] : 2 * knots[count-1] - knots[count-2]
            var (ab, bc, cd) = (sqrt(simd_distance(a, b)), sqrt(simd_distance(b, c)), sqrt(simd_distance(c, d)))
            if bc < 0.0001 { bc = 1 }
            if ab < 0.0001 { ab = bc }
            if cd < 0.0001 { cd = bc }
            // Slopes between neighbors give the tangents at both ends.
            let before = (b - a) / ab, along = (c - b) / bc, after = (d - c) / cd
            let start = (before - (c - a) / (ab + bc) + along) * bc
            let end = (along - (d - b) / (bc + cd) + after) * bc
            let step = c - b
            let square = 3 * step - 2 * start - end
            let cube = start + end - 2 * step
            let rise = square + weight * cube
            return b + weight * (start + weight * rise)
        }

        func tangent(_ t: Double) -> SIMD3<Double>? {
            let step = point(min(1, t + 0.0001)) - point(max(0, t - 0.0001))
            return step == .zero ? nil : simd_normalize(step)
        }
    }
}

/// The shortest turn between unit vectors. Choose the same axis as three.js
/// for opposite vectors, so cords match along their whole length.
func shortestTurn(from a: SIMD3<Double>, to b: SIMD3<Double>) -> simd_quatd {
    let real = simd_dot(a, b) + 1
    guard real < 1e-8 else { return simd_quatd(real: real, imag: simd_cross(a, b)).normalized }
    let axis: SIMD3<Double> = abs(a.x) > abs(a.z) ? [-a.y, a.x, 0] : [0, -a.z, a.y]
    return simd_quatd(real: 0, imag: axis).normalized
}

/// Unit shapes with the same dimensions as the three.js geometries.
struct DemoShape {
    let vertices: [DemoVertex]
    let indices: [UInt16]

    init(_ shape: DemoFixture.Shape) {
        func arc(_ steps: Int, to end: Float) -> [Float] { (0...steps).map { end * Float($0) / Float(steps) } }
        switch shape {
        case .box:
            var vertices = [DemoVertex](), indices = [UInt16]()
            for axis in 0..<3 {
                for sign: Float in [-1, 1] {
                    var normal = SIMD3<Float>.zero, u = SIMD3<Float>.zero, v = SIMD3<Float>.zero
                    normal[axis] = sign
                    u[(axis + 1) % 3] = 0.5
                    v[(axis + 2) % 3] = 0.5
                    let first = UInt16(vertices.count)
                    vertices += [-u - v, u - v, -u + v, u + v].map { DemoVertex(normal / 2 + $0, normal) }
                    indices += [0, 1, 2, 2, 1, 3].map { first + $0 }
                }
            }
            self.init(vertices: vertices, indices: indices)
        case .tube:
            // Repeat the rims so the flat ends keep a crisp edge.
            self.init(profile: [([0, -0.5], [0, -1]), ([1, -0.5], [0, -1]), ([1, -0.5], [1, 0]),
                                ([1, 0.5], [1, 0]), ([1, 0.5], [0, 1]), ([0, 0.5], [0, 1])], sides: 24)
        case .ball, .dome:
            let points = arc(shape == .ball ? 20 : 12, to: shape == .ball ? .pi : .pi / 2)
                .map { SIMD2<Float>(sin($0), cos($0)) }
            self.init(profile: points.map { ($0, $0) }, sides: 32)
        case .ring:
            let normals = arc(10, to: 2 * .pi).map { SIMD2<Float>(cos($0), sin($0)) }
            // A torus lies in the XY plane, unlike the shapes standing along Y.
            self.init(profile: normals.map { ([1, 0] + 0.13 * $0, $0) }, sides: 32, axis: 2)
        }
    }

    private init(vertices: [DemoVertex], indices: [UInt16]) {
        self.vertices = vertices
        self.indices = indices
    }

    private init(profile: [(SIMD2<Float>, SIMD2<Float>)], sides: Int, axis: Int = 1) {
        let vertices = profile.flatMap { point, normal in
            (0...sides).map { side in
                let angle = Float(side) * 2 * .pi / Float(sides)
                func place(_ v: SIMD2<Float>) -> SIMD3<Float> {
                    let across = v.x * cos(angle), around = v.x * sin(angle)
                    return axis == 1 ? [across, v.y, around] : [across, around, v.y]
                }
                return DemoVertex(place(point), place(normal))
            }
        }
        self.init(vertices: vertices, indices: Self.grid(rows: profile.count - 1, sides: sides))
    }

    /// Triangles between consecutive rings. A shorter tube uses a prefix.
    static func grid(rows: Int, sides: Int) -> [UInt16] {
        (0..<rows * sides).flatMap { cell in
            let a = UInt16(cell / sides * (sides + 1) + cell % sides), b = a + UInt16(sides + 1)
            return [a, b, a + 1, a + 1, b, b + 1]
        }
    }
}
