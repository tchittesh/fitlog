import Foundation

public struct CatalogExercise: Codable, Equatable, Sendable {
    public var name: String
    public var muscle: String
    public var kind: ExerciseKind
    public init(name: String, muscle: String, kind: ExerciseKind) { self.name = name; self.muscle = muscle; self.kind = kind }
}

public enum Catalog {
    /// Ignores word order, plurals and punctuation, so "Bench Press, Barbell" matches "Barbell Bench Press".
    public static func key(_ name: String) -> String {
        name.lowercased().split { !$0.isLetter && !$0.isNumber }
            .map { $0.count > 3 && $0.hasSuffix("s") && !$0.hasSuffix("ss") ? String($0.dropLast()) : String($0) }
            .sorted().joined(separator: " ")
    }

    /// Names already in use win, so history keeps matching.
    public static func adding(_ catalog: [CatalogExercise], to names: [String]) -> [CatalogExercise] {
        var seen = Set(names.map(key))
        return catalog.filter { seen.insert(key($0.name)).inserted }
    }
}
