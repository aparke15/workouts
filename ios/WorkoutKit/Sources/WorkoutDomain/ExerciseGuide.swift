import Foundation

/// Written guidance is available independently of the optional animation player.
public struct ExerciseGuide: Sendable, Equatable, Identifiable {
    public let entry: LibraryEntry
    /// The bundled animation's key. Nil for a shared exercise, which has none.
    public let catalogKey: String?
    public var id: String { ExerciseLibrary.key(entry.name) }
    public let setup, steps, mistakes: [String]
    public var cues: [String] { entry.cues }

    /// Only a resolved catalog name can enter the external search query, never text a person wrote.
    public var demoSearchURL: URL? {
        guard entry.shared == nil else { return nil }
        var url = URLComponents(string: "https://www.youtube.com/results")
        url?.queryItems = [URLQueryItem(name: "search_query", value: entry.name + " exercise form")]
        return url?.url
    }

    public static func find(_ name: String, in library: ExerciseLibrary = .builtIn) -> ExerciseGuide? {
        guard let entry = library.find(name) else { return nil }
        if let shared = entry.shared {
            return shared.howTo.map {
                ExerciseGuide(entry: entry, catalogKey: nil, setup: $0[.setup], steps: $0[.steps], mistakes: $0[.mistakes])
            }
        }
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
