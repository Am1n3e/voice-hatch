import Foundation

public struct ContextPolicy: Decodable, Equatable {
    public enum Source: String, Decodable, Equatable { case slackThread = "slack_thread" }
    public let sources: [Source]
    public let max_messages: Int
    public let max_chars: Int

    public func requestsSlackThread(forApplication name: String?) -> Bool {
        sources.contains(.slackThread) && name.map(Settings.normalizedApplicationName) == "slack"
    }
}

public struct CleanupContext: Encodable, Equatable {
    public struct Message: Encodable, Equatable {
        public let author: String?
        public let text: String

        public init(author: String?, text: String) {
            self.author = author
            self.text = text
        }
    }
    public let source: String
    public let messages: [Message]

    /// Retain the first visible message plus the latest replies, bounded by config.
    public static func slackThread(_ messages: [Message], policy: ContextPolicy) -> CleanupContext? {
        guard !messages.isEmpty, policy.max_messages > 0, policy.max_chars > 0 else { return nil }
        let filtered = messages.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !filtered.isEmpty else { return nil }
        let selected: [Message]
        if filtered.count <= policy.max_messages {
            selected = filtered
        } else if policy.max_messages == 1 {
            selected = [filtered.last!]
        } else {
            selected = [filtered[0]] + Array(filtered.suffix(policy.max_messages - 1))
        }
        // Budget prioritizes recent replies; reserve part of the budget for the
        // first visible message when more than one message is available.
        var budget = policy.max_chars
        var bounded: [Message] = []
        for message in selected.reversed() {
            guard budget > 0 else { break }
            let author = message.author.map { String($0.prefix(min(80, budget / 4))) }
            let authorSize = author?.count ?? 0
            let maxText = max(0, min(budget - authorSize, max(1, policy.max_chars / max(1, selected.count))))
            let text = String(message.text.prefix(maxText))
            if !text.isEmpty {
                bounded.append(Message(author: author, text: text))
                budget -= text.count + authorSize
            }
        }
        guard !bounded.isEmpty else { return nil }
        return CleanupContext(source: "slack_thread", messages: bounded.reversed())
    }
}

@MainActor
public protocol CleanupContextProvider {
    func capture(policy: ContextPolicy, application: String?) -> CleanupContext?
}

/// Used by the core's isolated tests and any app without a specific provider.
public struct NoCleanupContext: CleanupContextProvider {
    public init() {}
    public func capture(policy: ContextPolicy, application: String?) -> CleanupContext? { nil }
}
