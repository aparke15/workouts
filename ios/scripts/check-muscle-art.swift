import Foundation

/// Compile with the actual app drawing code. No simulator or app launch needed.
@main enum CheckMuscleArt {
    static func main() throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: "ios/WorkoutGuy/body-map.json"))
        let art = try JSONDecoder().decode(MuscleArt.self, from: data)
        precondition(art.shapes.count == 30 && Set(art.groups) == Set(art.shapes.map(\.muscle)))
        for shape in art.shapes {
            for x in [shape.at[0], 100 - shape.at[0]] {
                let point = CGPoint(x: x * 1.6, y: shape.at[1] * 1.6)
                precondition(art.pick(point, front: shape.view == "front", width: 160) == shape.muscle, shape.id)
            }
        }
        precondition(art.pick(CGPoint(x: 51 * 1.6, y: 165 * 1.6), front: true, width: 160) == "calves")
        precondition(art.pick(CGPoint(x: 50, y: 14), front: false, width: 100) == nil)
        precondition(art.pick(CGPoint(x: 5, y: 100), front: false, width: 100) == nil)
        print("All 30 shapes, mirrored points, near miss and empty space passed")
    }
}
