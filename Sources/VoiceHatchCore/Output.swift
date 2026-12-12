import Foundation

public enum DeliveryOutcome: Equatable {
    case pasted
    case copied
    case copiedPartial
    case copiedRaw
    case answered
}

/// Captures the original editable target before recording and delivers only the
/// completed transcript. Recovery copies never attempt insertion.
@MainActor
public protocol TranscriptOutput {
    func captureTarget()
    @discardableResult func captureTarget(includeSelection: Bool) -> String?
    func deliver(_ text: String) async throws -> DeliveryOutcome
    func copy(_ text: String) throws
    func cancel()
}

public extension TranscriptOutput {
    @discardableResult
    func captureTarget(includeSelection: Bool) -> String? {
        captureTarget()
        return nil
    }
}

@MainActor
public protocol TextOutputEnvironment: AnyObject {
    associatedtype Target: Equatable
    func focusedEditableTarget() -> Target?
    func captureRecordingTarget(includeSelection: Bool) -> (target: Target?, selectedText: String?)
    func isPasteTargetFocused(_ target: Target) -> Bool
    func writeClipboard(_ text: String) throws
    func postPaste(to target: Target, text: String) async -> Bool
    func reportFallback(_ reason: PasteFallback)
}

public enum PasteFallback: Equatable {
    case noInitialTarget, changedTarget, insertionFailed
}

public extension TextOutputEnvironment {
    func captureRecordingTarget(includeSelection: Bool) -> (target: Target?, selectedText: String?) {
        (focusedEditableTarget(), nil)
    }
    func isPasteTargetFocused(_ target: Target) -> Bool { focusedEditableTarget() == target }
    func reportFallback(_ reason: PasteFallback) {}
}

@MainActor
public final class SafeTranscriptOutput<Environment: TextOutputEnvironment>: TranscriptOutput {
    private let environment: Environment
    private var target: Environment.Target?
    public var capturedTarget: Environment.Target? { target }

    public init(environment: Environment) { self.environment = environment }

    public func captureTarget() {
        captureTarget(includeSelection: false)
    }

    @discardableResult
    public func captureTarget(includeSelection: Bool) -> String? {
        let capture = environment.captureRecordingTarget(includeSelection: includeSelection)
        target = capture.target
        return capture.selectedText
    }

    public func deliver(_ text: String) async throws -> DeliveryOutcome {
        try Task.checkCancellation()
        let original = target
        target = nil
        // Clipboard first: even applications that silently reject a synthetic
        // paste leave the complete transcript available for manual recovery.
        try requireText(text)
        try environment.writeClipboard(text)
        guard let original else {
            environment.reportFallback(.noInitialTarget)
            return .copied
        }
        guard environment.isPasteTargetFocused(original) else {
            environment.reportFallback(.changedTarget)
            try environment.writeClipboard(text)
            return .copied
        }
        let inserted = await environment.postPaste(to: original, text: text)
        try Task.checkCancellation()
        guard inserted else {
            environment.reportFallback(.insertionFailed)
            // Guarantee recovery even if another process touched the pasteboard.
            try environment.writeClipboard(text)
            return .copied
        }
        return .pasted
    }

    public func copy(_ text: String) throws {
        target = nil
        try requireText(text)
        try environment.writeClipboard(text)
    }

    public func cancel() {
        target = nil
    }

    private func requireText(_ text: String) throws {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ConfigurationError("No text to deliver")
        }
    }
}
