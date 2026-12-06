import AppKit
import ApplicationServices
import VoiceHatchCore

/// Reads only Slack's thread message list associated with the original reply field.
/// Never reads the channel behind the thread or message history from another app.
@MainActor
final class SlackThreadContextProvider: CleanupContextProvider {
    private let output: SafeTranscriptOutput<MacTextOutput>
    private let environment: MacTextOutput
    private var deadline: TimeInterval = 0

    init(output: SafeTranscriptOutput<MacTextOutput>, environment: MacTextOutput) {
        self.output = output
        self.environment = environment
    }

    func capture(policy: ContextPolicy, application: String?) -> CleanupContext? {
        guard policy.sources.contains(.slackThread), application?.lowercased() == "slack" else { return nil }
        deadline = ProcessInfo.processInfo.systemUptime + 2.0
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.tinyspeck.slackmacgap",
              let target = output.capturedTarget,
              environment.focusedEditableTarget() == target else {
            log("Slack thread skipped: original reply field no longer focused")
            return nil
        }
        guard names(target.element).contains(where: { $0.lowercased().hasPrefix("reply to thread") }) else {
            log("Slack thread skipped: not a thread reply field")
            return nil
        }
        guard let list = threadList(associatedWith: target.element) else {
            log("Slack thread skipped: no thread message list")
            return nil
        }

        // The message list can be virtualized; read at most the parent and a
        // bounded recent tail of the exposed children, never scroll the UI.
        let groups = recentChildren(list, limit: max(16, policy.max_messages * 3))
        log("Slack thread list exposed \(groups.count) child elements")
        let messages = groups.flatMap { self.messages(from: $0, depth: 5) }
        let context = CleanupContext.slackThread(messages, policy: policy)
        if let context { log("Slack thread captured (\(context.messages.count) messages)") }
        else { log("Slack thread skipped: no readable messages") }
        return context
    }

    private var withinDeadline: Bool { ProcessInfo.processInfo.systemUptime < deadline }

    private func log(_ message: String) {
        #if DEBUG
        FileHandle.standardError.write(Data(("VoiceHatch context: " + message + "\n").utf8))
        #endif
    }

    private func threadList(associatedWith field: AXUIElement) -> AXUIElement? {
        var node: AXUIElement? = field
        for _ in 0..<12 {
            guard let current = node else { break }
            if isThreadList(current) { return current }
            if names(current).contains(where: { $0.lowercased().hasPrefix("thread in conversation") }) {
                return findThreadList(in: current, depth: 4)
            }
            if role(current) == kAXWindowRole || role(current) == kAXApplicationRole { break }
            node = elementAttribute(current, kAXParentAttribute)
        }
        return nil
    }

    private func isThreadList(_ element: AXUIElement) -> Bool {
        let r = role(element)
        guard r == kAXListRole || r == kAXOutlineRole || r == kAXGroupRole else { return false }
        return names(element).contains { name in
            let lower = name.lowercased()
            return lower.hasPrefix("thread with ") || lower.hasPrefix("thread in #")
        }
    }

    private func findThreadList(in node: AXUIElement, depth: Int) -> AXUIElement? {
        if isThreadList(node) { return node }
        guard depth > 0, withinDeadline else { return nil }
        for child in children(node, limit: 12) {
            if let result = findThreadList(in: child, depth: depth - 1) { return result }
        }
        return nil
    }

    private func messages(from group: AXUIElement, depth: Int) -> [CleanupContext.Message] {
        guard depth >= 0, withinDeadline, role(group) == kAXGroupRole else { return [] }
        // Chromium may insert anonymous AXGroup wrappers that are flattened in
        // the Accessibility Inspector. Descend only these structural groups.
        let label = names(group).first?.lowercased() ?? ""
        guard !label.contains("reaction"), !label.contains("composer"), !label.contains("attachment") else { return [] }
        let items = children(group, limit: 40)
        // Slack exposes a message timestamp link named "... Open in channel".
        // This avoids reading composer groups, reply counts and controls.
        guard let timestamp = items.firstIndex(where: {
            role($0) == "AXLink" && (names($0) + [stringAttribute($0, kAXHelpAttribute), stringAttribute($0, kAXValueAttribute)].compactMap { $0 }).contains { $0.lowercased().contains("open in channel") }
        }) else {
            // Each message is read independently; never treat the reply
            // composer or a reply-count wrapper as message content.
            return items.flatMap { messages(from: $0, depth: depth - 1) }
        }
        let author = items[..<timestamp].first(where: { role($0) == kAXButtonRole })
            .flatMap { names($0).first }
        var text: [String] = []
        for item in items.dropFirst(timestamp + 1) {
            collectBody(item, into: &text, depth: 4)
        }
        let body = text.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return [] }
        return [.init(author: author, text: body)]
    }

    private func collectBody(_ element: AXUIElement, into text: inout [String], depth: Int) {
        guard depth >= 0, text.count < 40, withinDeadline else { return }
        let r = role(element)
        if r == kAXStaticTextRole {
            if let value = stringAttribute(element, kAXValueAttribute) ?? names(element).first, !value.isEmpty {
                text.append(String(value.prefix(4000)))
            }
        } else if r == "AXLink" {
            // Only the accessible link label, not a downloaded page or file.
            if let label = names(element).first ?? stringAttribute(element, kAXValueAttribute), !label.isEmpty {
                text.append(String(label.prefix(400)))
            }
        } else if r == kAXGroupRole || r == kAXListRole {
            let label = names(element).first?.lowercased() ?? ""
            guard !label.contains("reaction"), !label.contains("composer"), !label.contains("attachment") else { return }
            for child in children(element, limit: 20) { collectBody(child, into: &text, depth: depth - 1) }
        }
    }

    private func recentChildren(_ element: AXUIElement, limit: Int) -> [AXUIElement] {
        let all = exposedChildren(element)
        if all.count <= limit { return all }
        return Array(all.prefix(1)) + Array(all.suffix(limit - 1))
    }

    private func children(_ element: AXUIElement, limit: Int) -> [AXUIElement] {
        Array(exposedChildren(element).prefix(limit))
    }

    // Chromium accessibility implementations may expose AXChildren as an
    // ordinary array but not support the indexed range API consistently.
    private func exposedChildren(_ element: AXUIElement) -> [AXUIElement] {
        (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    private func names(_ element: AXUIElement) -> [String] {
        guard withinDeadline else { return [] }
        let keys = [kAXTitleAttribute, kAXDescriptionAttribute, "AXLabel", "AXPlaceholderValue"]
        var values: CFArray?
        if AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &values) == .success,
           let values = values as? [Any] {
            return values.compactMap { $0 as? String }.filter { !$0.isEmpty }
        }
        return keys.compactMap { stringAttribute(element, $0) }.filter { !$0.isEmpty }
    }

    private func role(_ element: AXUIElement) -> String { stringAttribute(element, kAXRoleAttribute) ?? "" }

    private func stringAttribute(_ element: AXUIElement, _ name: String) -> String? {
        attribute(element, name) as? String
    }

    private func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        guard withinDeadline else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }
}
