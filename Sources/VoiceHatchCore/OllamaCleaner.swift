import Foundation

/// Formats the completed transcript using the explicitly selected prompt.
public protocol TextCleaner {
    func clean(_ transcript: String, prompt: String, context: CleanupContext?, reference: ProfileReference?,
               selectedText: String?, configuration: Configuration.Cleanup) async throws -> String
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        // A loopback service must never redirect dictated text elsewhere.
        completionHandler(nil)
    }
}

public struct OllamaCleaner: TextCleaner {
    public init() {}

    public func clean(_ transcript: String, prompt: String, context: CleanupContext? = nil, reference: ProfileReference? = nil,
                      selectedText: String? = nil, configuration: Configuration.Cleanup) async throws -> String {
        try Task.checkCancellation()
        guard let base = URLComponents(string: configuration.base_url),
              base.scheme == "http",
              ["127.0.0.1", "localhost", "[::1]", "::1"].contains(base.host ?? ""),
              base.user == nil, base.password == nil,
              base.query == nil, base.fragment == nil,
              base.path.isEmpty || base.path == "/",
              let url = base.url?.appendingPathComponent("api").appendingPathComponent("chat")
        else {
            throw ConfigurationError("Cleanup requires a local Ollama address")
        }

        let model = configuration.model
        guard !model.lowercased().hasSuffix(":cloud"), !model.lowercased().hasSuffix("-cloud") else {
            throw ConfigurationError("Cleanup requires a local model")
        }

        let messages = try CleanupInput(transcript: transcript, context: context, reference: reference, selectedText: selectedText)
            .messages(prompt: prompt, systemPrompt: configuration.system_prompt)
        let body = ChatRequest(
            model: model,
            messages: messages,
            options: .init(temperature: configuration.temperature)
        )
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = TimeInterval(configuration.timeout_seconds)
        config.timeoutIntervalForResource = TimeInterval(configuration.timeout_seconds)
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.connectionProxyDictionary = [:]
        let session = URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else {
            throw ConfigurationError("Invalid Ollama response")
        }
        guard (200..<300).contains(http.statusCode) else {
            // Do not surface response bodies: they may contain private transcript content.
            throw ConfigurationError("Ollama cleanup failed (HTTP \(http.statusCode))")
        }
        let result = try JSONDecoder().decode(ChatResponse.self, from: data)
        let text = result.message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.done, result.done_reason != "length", !text.isEmpty else {
            throw ConfigurationError("Ollama returned incomplete or empty cleanup text")
        }
        return text
    }

    private struct ChatRequest: Encodable {
        struct Options: Encodable { let temperature: Double }
        let model: String
        let messages: [CleanupInput.Message]
        let stream = false
        let think = false
        let options: Options
    }

    private struct ChatResponse: Decodable {
        let message: CleanupInput.Message
        let done: Bool
        let done_reason: String?
    }
}


/// The structured user payload used by Ollama.
public struct CleanupInput: Equatable {
    public struct Message: Codable, Equatable {
        public let role: String
        public let content: String
    }

    public let transcript: String
    public let context: CleanupContext?
    public let reference: ProfileReference?
    public let selectedText: String?

    public init(transcript: String, context: CleanupContext? = nil, reference: ProfileReference? = nil,
                selectedText: String? = nil) {
        self.transcript = transcript
        self.context = context
        self.reference = reference.flatMap { $0.isEmpty ? nil : $0 }
        self.selectedText = selectedText.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    public func messages(prompt: String, systemPrompt: String) throws -> [Message] {
        var sections: [String] = []

        // Static per-profile sections come first to maximize prefix KV-cache hits across recordings.
        let instructions = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        sections.append("**Transformation instructions:**\n" + Self.fenced(instructions, language: "text"))

        if let vocabulary = reference?.vocabulary, !vocabulary.isEmpty {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let json = String(decoding: try encoder.encode(vocabulary), as: UTF8.self)
            sections.append("**Vocabulary:**\n" + Self.fenced(json, language: "json"))
        }

        var contextParts: [String] = []
        if let context, !context.messages.isEmpty {
            let lines = context.messages.map { message -> String in
                if let author = message.author?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
                    return "\(author): \(message.text)"
                }
                return message.text
            }
            let label = context.source == "slack_thread" ? "Slack thread" : context.source
            contextParts.append("[\(label)]\n" + lines.joined(separator: "\n"))
        }
        if let selectedText {
            contextParts.append("[Selected text]\n" + selectedText)
        }
        if !contextParts.isEmpty {
            sections.append("**Context:**\n" + Self.fenced(contextParts.joined(separator: "\n\n"), language: "text"))
        }

        sections.append("**Original transcribed text:**\n" + Self.fenced(transcript, language: "text"))

        return [
            Message(role: "system", content: systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)),
            Message(role: "user", content: sections.joined(separator: "\n\n"))
        ]
    }

    private static func fenced(_ content: String, language: String) -> String {
        var longestRun = 0
        var currentRun = 0
        for ch in content {
            if ch == "`" {
                currentRun += 1
                if currentRun > longestRun { longestRun = currentRun }
            } else {
                currentRun = 0
            }
        }
        let fence = String(repeating: "`", count: max(3, longestRun + 1))
        return "\(fence)\(language)\n\(content)\n\(fence)"
    }
}
