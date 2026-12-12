import Foundation

enum PasteDiagnostics {
    enum Stage: String {
        case startup, preparation, capture, delivery, preflight, confirmation
    }

    enum Reason: String {
        case accessibilityGranted, accessibilityDenied, noFrontmostApp, frontmostAppIsVoiceHatch
        case frontmostAppTerminated, focusedElementUnavailable, invalidFocusedElement
        case focusedTargetCaptured, systemFocusedElementUnavailable, applicationFocusPresent
        case applicationRoleRead
        case elementPIDUnavailable, elementFromDifferentApp, roleUnavailable, unsupportedRole
        case secureField, disabledField, protectedField, explicitlyReadOnly, editabilityUnproven
        case frontmostAppChanged, focusedElementChanged, selectionChanged, clipboardChanged
        case cancelled, modifiersHeld, modifiersReengaged, eventPostingDenied, secureEventInput
        case eventSourceUnavailable, pasteEventUnavailable
        case selectionUnavailableBeforePaste, selectionUnavailableAfterPaste, selectionUnchanged
    }

    private static let queue = DispatchQueue(label: "local.voicehatch.paste-diagnostics")
    private static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/VoiceHatch", isDirectory: true)
    private static let maxBytes: UInt64 = 32 * 1024

    // Accept only fixed diagnostic codes and optional numeric AX status.
    static func record(_ stage: Stage, _ reason: Reason, axError: Int32? = nil) {
        let timestamp = Date()
        queue.async {
            let status = axError.map { " axError=\($0)" } ?? ""
            let line = "\(timestamp.ISO8601Format()) \(stage.rawValue) \(reason.rawValue)\(status)\n"
            try? append(Data(line.utf8))
        }
    }

    private static func append(_ line: Data) throws {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let log = directory.appendingPathComponent("auto-paste.log")
        if !files.fileExists(atPath: log.path) {
            guard files.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                return
            }
        }
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        // Keep one small file. Start a fresh window when it fills.
        if try handle.seekToEnd() + UInt64(line.count) > maxBytes {
            try handle.truncate(atOffset: 0)
            try handle.seek(toOffset: 0)
        }
        try handle.write(contentsOf: line)
    }
}
