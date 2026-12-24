import Foundation

/// How to do each exercise: steps and photo names from free-exercise-db, plus short cues.
public struct GuideLibrary: Decodable, Sendable {
    public struct Entry: Decodable, Equatable, Sendable { public var images: [String]; public var steps: [String] }
    public struct Guide: Equatable, Sendable {
        public var shown: String
        public var images: [String]
        public var steps: [String]
        public var tips: [String]
        /// The photos are of a slightly different exercise, or one with another name.
        public var isStandIn: Bool
    }
    var commit: String
    var guides: [String: Entry]
    var aliases: [String: String]
    var tips: [String: [String]]

    /// Matches exact names and hand-checked stand-ins only: no guide is better than the wrong one.
    public func guide(_ name: String) -> Guide? {
        let key = Catalog.key(name)
        func find<V>(_ d: [String: V]) -> (key: String, value: V)? { d[name].map { (name, $0) } ?? d.first { Catalog.key($0.key) == key } }
        let target = find(aliases)?.value
        let cues = find(tips)?.value ?? []
        guard let hit = target.flatMap({ t in guides[t].map { (key: t, value: $0) } }) ?? find(guides) else {
            return cues.isEmpty ? nil : Guide(shown: name, images: [], steps: [], tips: cues, isStandIn: false)
        }
        return Guide(shown: hit.key, images: hit.value.images, steps: hit.value.steps, tips: cues, isStandIn: target != nil && !hit.value.images.isEmpty)
    }

    /// Pinned to one version of the library, so photos can't change underneath the app.
    public func photoURL(_ image: String) -> URL? {
        URL(string: "https://raw.githubusercontent.com/yuhonas/free-exercise-db/\(commit)/exercises/")?.appending(path: image)
    }
    public static func videoSearch(_ name: String) -> URL {
        var c = URLComponents(string: "https://www.youtube.com/results")!
        c.queryItems = [URLQueryItem(name: "search_query", value: "how to \(name) proper form")]
        return c.url!
    }
}
