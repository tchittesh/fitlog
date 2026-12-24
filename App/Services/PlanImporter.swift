import FitnessCore
import Foundation

enum PlanImporter {
    static let presets: [PlanDraft] = bundled("presets") ?? []
    static let personal: PlanDraft? = bundled("my-plan")

    /// Plan exercises first, so their JEFIT spelling wins over the public list's.
    static let catalog: [CatalogExercise] = {
        var planned: [CatalogExercise] = []
        for plan in [personal].compactMap({ $0 }) + presets {
            for day in plan.days {
                for item in day.items where !planned.contains(where: { $0.name == item.name }) {
                    planned.append(CatalogExercise(name: item.name, muscle: day.name, kind: item.kind))
                }
            }
        }
        // exercises.json comes from github.com/yuhonas/free-exercise-db (public domain).
        return planned + Catalog.adding(bundled("exercises") ?? [], to: planned.map(\.name))
    }()

    private static func bundled<T: Decodable>(_ name: String) -> T? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json"), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func load(_ text: String) async throws -> PlanDraft {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), url.scheme == "https" || url.scheme == "http", url.host() != nil else { throw AppError("That isn't a web address.") }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AppError("The site didn't return that page.") }
        let html = String(decoding: data, as: UTF8.self)
        if JefitPage.canParse(url), let plan = JefitPage.parse(html: html, source: text) { return plan }

        let page = PageText.lines(html).joined(separator: "\n")
        guard page.count < 400_000 else { throw AppError("That page is too long to read as a workout plan.") }
        let reply = try await ClaudeClient.send(system: PlanExtraction.system, messages: [ClaudeAPI.user(page)], schema: PlanExtraction.schema)
        guard let plan = try reply.decode(PlanExtraction.self).draft(source: text) else { throw AppError("No workout plan was found on that page.") }
        return plan
    }
}
