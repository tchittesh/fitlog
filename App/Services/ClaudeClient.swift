import FitnessCore
import Foundation

enum ClaudeClient {
    static func send(system: String, messages: [JSONValue], tools: [JSONValue] = [], schema: JSONValue? = nil, effort: String = "medium") async throws -> ClaudeReply {
        guard let key = Secret.claudeKey.value else { throw AppError("Add your Claude API key in Settings first.") }
        let request = try ClaudeAPI.request(apiKey: key, system: system, messages: messages, tools: tools, schema: schema, effort: effort)
        var attempt = 0
        while true {
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                return try ClaudeAPI.parse(data: data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
            } catch let error as ClaudeError where attempt == 0 && error.isWorthRetrying {
                attempt += 1
                try await Task.sleep(for: .seconds(2))
            }
        }
    }
}

private extension ClaudeError {
    var isWorthRetrying: Bool {
        switch self {
        case .api(let status, _): status >= 500
        case .noUsableOutput: true
        default: false
        }
    }
}
