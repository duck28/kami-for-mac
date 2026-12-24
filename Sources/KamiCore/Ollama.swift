import Foundation

public enum JSONValue: Codable, Equatable, Sendable {
    case string(String), number(Double), bool(Bool), object([String: JSONValue]), array([JSONValue]), null
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([String: JSONValue].self) { self = .object(v) }
        else { self = .array(try c.decode([JSONValue].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
    public var string: String? { if case .string(let s) = self { return s }; return nil }
}

public struct ToolCall: Codable, Equatable, Sendable {
    public struct Function: Codable, Equatable, Sendable {
        public var name: String
        public var arguments: [String: JSONValue]
    }
    public var function: Function
}

public struct ChatMessage: Codable, Equatable, Sendable {
    public var role: String
    public var content: String
    public var images: [String]?
    public var tool_calls: [ToolCall]?
    public var tool_name: String?
    public init(_ role: String, _ content: String, images: [String]? = nil, toolCalls: [ToolCall]? = nil, toolName: String? = nil) {
        self.role = role; self.content = content; self.images = images; tool_calls = toolCalls; tool_name = toolName
    }
}

public struct OllamaModel: Decodable, Identifiable, Equatable, Sendable {
    public var id: String { name }
    public let name: String
    public let size: Int64?
    public let capabilities: [String]?
    /// Set for Ollama's cloud models, which Ollama runs on its own servers.
    public let remoteHost: String?
    enum CodingKeys: String, CodingKey { case name, size, capabilities, remoteHost = "remote_host" }
    public var isCloud: Bool { remoteHost?.isEmpty == false || name.hasSuffix(":cloud") || name.hasSuffix("-cloud") }
    public func can(_ c: String) -> Bool { capabilities?.contains(c) ?? false }
    public var isEmbedding: Bool { can("embedding") || (capabilities == nil && name.contains("embed")) }
}

public enum OllamaError: LocalizedError, Equatable {
    case badHost, unreachable, server(String)
    public var errorDescription: String? {
        switch self {
        case .badHost: return "The Ollama address is not valid."
        case .unreachable: return "Ollama isn't running. Start the Ollama app, then try again."
        case .server(let m): return "Ollama: \(m)"
        }
    }
}

public enum ChatEvent: Equatable, Sendable { case text(String), thinking(String), tools([ToolCall]) }

public struct PullProgress: Decodable, Sendable {
    public let status: String?
    public let total: Int64?
    public let completed: Int64?
    let error: String?
}

public struct OllamaClient: Sendable {
    public let base: URL
    public init(host: String) throws {
        var h = host.trimmingCharacters(in: .whitespaces)
        if !h.contains("://") { h = "http://" + h }
        while h.hasSuffix("/") { h.removeLast() }
        guard let u = URL(string: h), ["http", "https"].contains(u.scheme), u.host?.isEmpty == false else { throw OllamaError.badHost }
        base = u
    }

    /// True when requests stay on this Mac.
    public var isLocal: Bool { ["localhost", "127.0.0.1", "::1", "[::1]"].contains(base.host ?? "") }

    struct ErrorBody: Decodable { let error: String }
    struct Chunk: Decodable {
        struct Message: Decodable { let content: String?; let thinking: String?; let tool_calls: [ToolCall]? }
        let message: Message?
        let error: String?
    }

    public static func events(line: String) throws -> [ChatEvent] {
        guard !line.isEmpty else { return [] }
        let c = try JSONDecoder().decode(Chunk.self, from: Data(line.utf8))
        if let e = c.error { throw OllamaError.server(e) }
        var out: [ChatEvent] = []
        if let t = c.message?.thinking, !t.isEmpty { out.append(.thinking(t)) }
        if let t = c.message?.content, !t.isEmpty { out.append(.text(t)) }
        if let t = c.message?.tool_calls, !t.isEmpty { out.append(.tools(t)) }
        return out
    }

    private func request(_ path: String, _ body: [String: JSONValue]?, timeout: TimeInterval) throws -> URLRequest {
        var r = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: timeout)
        if let body {
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONEncoder().encode(body)
        }
        return r
    }

    private func data(_ path: String, _ body: [String: JSONValue]?, timeout: TimeInterval) async throws -> Data {
        do {
            let (d, resp) = try await URLSession.shared.data(for: request(path, body, timeout: timeout))
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
                throw OllamaError.server((try? JSONDecoder().decode(ErrorBody.self, from: d))?.error ?? "unexpected answer")
            }
            return d
        } catch let e as URLError where e.code != .cancelled { throw OllamaError.unreachable }
    }

    private func lines(_ path: String, _ body: [String: JSONValue], _ handle: (String) async throws -> Void) async throws {
        do {
            let (bytes, resp) = try await URLSession.shared.bytes(for: request(path, body, timeout: 900))
            let ok = (resp as? HTTPURLResponse)?.statusCode == 200
            for try await line in bytes.lines {
                if !ok { throw OllamaError.server((try? JSONDecoder().decode(ErrorBody.self, from: Data(line.utf8)))?.error ?? line) }
                try await handle(line)
            }
            if !ok { throw OllamaError.server("unexpected answer") }
        } catch let e as URLError where e.code != .cancelled { throw OllamaError.unreachable }
    }

    public func models() async throws -> [OllamaModel] {
        struct Tags: Decodable { let models: [OllamaModel] }
        return try JSONDecoder().decode(Tags.self, from: await data("api/tags", nil, timeout: 5)).models
    }

    public func chat(model: String, messages: [ChatMessage], tools: [JSONValue] = [], think: Bool? = nil,
                     temperature: Double, context: Int, onEvent: @Sendable (ChatEvent) async -> Void) async throws {
        let msgs = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(messages))
        var body: [String: JSONValue] = [
            "model": .string(model), "messages": msgs, "stream": .bool(true),
            "options": .object(["temperature": .number(temperature), "num_ctx": .number(Double(context))])
        ]
        if !tools.isEmpty { body["tools"] = .array(tools) }
        if let think { body["think"] = .bool(think) }
        try await lines("api/chat", body) { line in
            try Task.checkCancellation()
            for e in try Self.events(line: line) { await onEvent(e) }
        }
    }

    public func embed(model: String, input: [String]) async throws -> [[Float]] {
        struct R: Decodable { let embeddings: [[Float]] }
        let d = try await data("api/embed", ["model": .string(model), "input": .array(input.map { .string($0) })], timeout: 300)
        return try JSONDecoder().decode(R.self, from: d).embeddings
    }

    public func pull(_ model: String, progress: @Sendable (PullProgress) async -> Void) async throws {
        try await lines("api/pull", ["model": .string(model)]) { line in
            let p = try JSONDecoder().decode(PullProgress.self, from: Data(line.utf8))
            if let e = p.error { throw OllamaError.server(e) }
            await progress(p)
        }
    }
}
