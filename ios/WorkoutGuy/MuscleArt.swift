import CoreGraphics
import Foundation

/// Generated from bodyPaths.ts. Coordinates use the original 100 × 200 grid.
struct MuscleArt: Decodable, Sendable {
    static let shared: MuscleArt = {
        guard let url = Bundle.main.url(forResource: "body-map", withExtension: "json"),
              let data = try? Data(contentsOf: url), let art = try? JSONDecoder().decode(Self.self, from: data)
        else { preconditionFailure("Missing bundled body map") }
        return art
    }()

    let groups: [String]
    private let body, head, shin: [Double]
    let shapes: [Shape]
    struct Shape: Decodable, Sendable {
        let id, view, muscle: String
        let at, curve: [Double]
        let pair: Bool
    }

    struct Region {
        let muscle: String?
        let path: CGPath
    }

    func regions(front: Bool, width: CGFloat) -> [Region] {
        let scale = width / 100
        func region(_ curve: [Double], pair: Bool = false, muscle: String? = nil) -> Region {
            let path = CGMutablePath()
            for mirror in [false, true] where !mirror || pair {
                func point(_ i: Int) -> CGPoint {
                    CGPoint(x: (mirror ? 100 - curve[i] : curve[i]) * scale, y: curve[i + 1] * scale)
                }
                path.move(to: point(0))
                for i in stride(from: 2, to: curve.count, by: 4) {
                    path.addQuadCurve(to: point(i + 2), control: point(i))
                }
                path.closeSubpath()
            }
            return Region(muscle: muscle, path: path)
        }
        var result = [region(body), region(head)]
        if front { result.append(region(shin, pair: true)) }
        for shape in shapes where shape.view == (front ? "front" : "back") {
            result.append(region(shape.curve, pair: shape.pair, muscle: shape.muscle))
        }
        return result
    }

    func pick(_ point: CGPoint, front: Bool, width: CGFloat) -> String? {
        let targets = regions(front: front, width: width).reversed().filter { $0.muscle != nil }
        // Every fill takes precedence over every halo. Smallest shape wins overlaps.
        if let hit = targets.first(where: { $0.path.contains(point) }) { return hit.muscle }
        return targets.first {
            $0.path.copy(strokingWithWidth: 10, lineCap: .butt, lineJoin: .miter, miterLimit: 4).contains(point)
        }?.muscle
    }
}
