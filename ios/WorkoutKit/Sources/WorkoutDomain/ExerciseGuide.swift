import Foundation

/// Written guidance is available independently of the optional animation player.
public struct ExerciseGuide: Sendable, Equatable, Identifiable {
    public let entry: LibraryEntry
    public let catalogKey: String
    public var id: String { catalogKey }
    public let setup, steps, mistakes: [String]
    public var cues: [String] { entry.cues }

    /// Only a resolved catalog name can enter the external search query.
    public var demoSearchURL: URL? {
        var url = URLComponents(string: "https://www.youtube.com/results")
        url?.queryItems = [URLQueryItem(name: "search_query", value: entry.name + " exercise form")]
        return url?.url
    }

    public static func find(_ name: String) -> ExerciseGuide? {
        guard let entry = ExerciseLibrary.builtIn.find(name) else { return nil }
        let key = ExerciseLibrary.key(entry.name)
        guard let text = instructions[key] else { return nil }
        return ExerciseGuide(entry: entry, catalogKey: key, setup: text.setup,
                             steps: text.steps, mistakes: text.mistakes)
    }

    private struct Instructions: Decodable, Sendable {
        let setup, steps, mistakes: [String]
    }

    // A missing or incompatible guide bundle must not disable exercise search or logging.
    private static let instructions: [String: Instructions] = {
        struct File: Decodable {
            let format: String
            let guides: [String: Instructions]
        }
        guard let url = Bundle.module.url(forResource: "exercise-guides", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data),
              file.format == "workout-guy/ios-exercise-guides@1" else { return [:] }
        return file.guides
    }()
}
