import Foundation

public enum ClaudeError: LocalizedError, Equatable {
    case api(status: Int, message: String), refused, cutOff, noUsableOutput, badResponse
    public var errorDescription: String? {
        switch self {
        case .api(401, _): "Claude rejected the API key. Check it in Settings."
        case .api(429, _): "Claude is rate limiting this key. Wait a minute and try again."
        case .api(_, let m): "Claude API: \(m)"
        case .refused: "Claude declined to answer this request."
        case .cutOff: "Claude's answer was cut off. Try again."
        case .noUsableOutput: "Claude's answer didn't come back in the expected form. Try again."
        case .badResponse: "Couldn't read the response from Claude."
        }
    }
}

public enum ClaudeAPI {
    public static let model = "claude-opus-5-6"

    public static func request(apiKey: String, system: String, messages: [JSONValue],
                               tools: [JSONValue] = [], schema: JSONValue? = nil, effort: String = "medium") throws -> URLRequest {
        var config: [String: JSONValue] = ["effort": .string(effort)]
        if let schema { config["format"] = ["type": "json_schema", "schema": schema] }
        var body: [String: JSONValue] = [
            "model": .string(model), "max_tokens": 16000, "system": .string(system),
            "messages": .array(messages), "output_config": .object(config),
            "fallbacks": "default", "cache_control": ["type": "ephemeral"],
        ]
        if !tools.isEmpty { body["tools"] = .array(tools) }
        var r = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!, timeoutInterval: 300)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        r.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        r.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]  // stable bytes, so prompt caching works
        r.httpBody = try encoder.encode(JSONValue.object(body))
        return r
    }

    public static func parse(data: Data, status: Int) throws -> ClaudeReply {
        let json = try? JSONDecoder().decode(JSONValue.self, from: data)
        guard status == 200 else {
            throw ClaudeError.api(status: status, message: json?["error"]?["message"]?.string ?? "HTTP \(status)")
        }
        guard let json, let content = json["content"]?.array else { throw ClaudeError.badResponse }
        switch json["stop_reason"]?.string {
        case "refusal": throw ClaudeError.refused
        case "max_tokens", "model_context_window_exceeded": throw ClaudeError.cutOff
        case "schema_enforcement_failed": throw ClaudeError.noUsableOutput
        default: return ClaudeReply(content: content, stopReason: json["stop_reason"]?.string ?? "")
        }
    }

    public static func user(_ text: String, jpegBase64: String? = nil) -> JSONValue {
        var blocks: [JSONValue] = []
        if let jpegBase64 {
            blocks.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": .string(jpegBase64)]])
        }
        blocks.append(["type": "text", "text": .string(text)])
        return ["role": "user", "content": .array(blocks)]
    }
}

public struct ClaudeReply: Sendable {
    public struct ToolCall: Sendable { public var id: String, name: String, input: JSONValue }
    public var content: [JSONValue]
    public var stopReason: String

    /// Append to the conversation exactly as received.
    public var message: JSONValue { ["role": "assistant", "content": .array(content)] }
    public var text: String {
        content.filter { $0["type"]?.string == "text" }.compactMap { $0["text"]?.string }.joined(separator: "\n\n")
    }
    /// Only populated when Claude is actually waiting on tools.
    public var toolCalls: [ToolCall] {
        guard stopReason == "tool_use" else { return [] }
        return content.compactMap { b in
            guard b["type"]?.string == "tool_use", let id = b["id"]?.string, let name = b["name"]?.string else { return nil }
            return ToolCall(id: id, name: name, input: b["input"] ?? .object([:]))
        }
    }
    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        guard let last = content.last(where: { $0["type"]?.string == "text" })?["text"]?.string,
              let value = try? JSONDecoder().decode(T.self, from: Data(last.utf8)) else { throw ClaudeError.noUsableOutput }
        return value
    }
}
