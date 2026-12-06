import Darwin
import Foundation
import Yams

public struct QueuedQuestion: Identifiable, Equatable {
    public let id: UUID
    public let question: String
    public let context: String
    public let answerURL: URL
    public let createdAt: Date
}

/// A local filesystem queue. The request directory and the final answer are
/// publication markers: neither becomes visible until its content is complete.
public struct QuestionQueue {
    public static let changed = Notification.Name("local.voicehatch.questions.changed")
    public let directory: URL

    public init(directory: URL? = nil) {
        self.directory = (directory ?? Self.defaultDirectory).standardizedFileURL.resolvingSymlinksInPath()
    }

    public static var defaultDirectory: URL {
        let home = ProcessInfo.processInfo.environment["VOICEHATCH_STATE_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/voicehatch", isDirectory: true)
        return home.appendingPathComponent("questions", isDirectory: true)
    }

    private struct FrontMatter: Decodable {
        // Older queued questions included a version. New requests need only a question.
        let version: Int?
        let question: String
    }

    private struct Record: Codable {
        let id: UUID
        let outputPath: String
        let createdAt: Date
    }

    /// A receipt written before publishing the answer. If the app exits after
    /// publication but before marking completion, the inode identifies our
    /// published file rather than someone else's file at the same path.
    private struct Receipt: Codable {
        let device: Int64
        let inode: UInt64
    }

    private static func parse(_ data: Data) throws -> (question: String, context: String) {
        guard data.count <= 1_048_576, var source = String(data: data, encoding: .utf8) else {
            throw ConfigurationError("Question must be UTF-8 Markdown, at most 1 MiB")
        }
        if source.hasPrefix("\u{feff}") { source.removeFirst() }
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first == "---",
              let end = lines.dropFirst().firstIndex(of: "---") else {
            throw ConfigurationError("Question Markdown must begin with YAML front matter enclosed by ---")
        }
        let yaml = lines[1..<end].joined(separator: "\n")
        let metadata: FrontMatter
        do {
            metadata = try YAMLDecoder().decode(FrontMatter.self, from: yaml)
        } catch {
            throw ConfigurationError("Invalid question front matter: \(error.localizedDescription)")
        }
        guard metadata.version == nil || metadata.version == 1 else { throw ConfigurationError("Unsupported question version") }
        let question = metadata.question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { throw ConfigurationError("Front matter question must not be empty") }
        return (question, lines[(end + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Validate and snapshot the input, then publish one queue directory.
    /// No answer file is created by enqueue, even with an explicit destination.
    public func enqueue(markdown: URL, output: URL? = nil) throws -> QueuedQuestion {
        let info = try markdown.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, size <= 1_048_576 else {
            throw ConfigurationError("Question must be a regular Markdown file, at most 1 MiB")
        }
        let data = try Data(contentsOf: markdown)
        let content = try Self.parse(data)
        let id = UUID()
        let destination = requestDirectory(id)
        let answerURL: URL
        if let output {
            let parent = output.standardizedFileURL.deletingLastPathComponent().resolvingSymlinksInPath()
            answerURL = parent.appendingPathComponent(output.lastPathComponent, isDirectory: false)
            guard !answerURL.path.hasPrefix(directory.path + "/"), answerURL.path != directory.path else {
                throw ConfigurationError("An explicit answer path must be outside the question queue")
            }
        } else {
            answerURL = destination.appendingPathComponent("answer.md")
        }
        guard !answerURL.path.contains("\n"), !answerURL.path.contains("\r") else {
            throw ConfigurationError("Answer path must be a single line")
        }
        try ensureAbsent(answerURL)
        if output != nil { try validateParent(answerURL) }
        let record = Record(id: id, outputPath: answerURL.path, createdAt: Date())

        return try withLock {
            // Serialize reservations across concurrent CLI processes.
            if try pending().contains(where: { sameDestination($0.answerURL, answerURL) }) {
                throw ConfigurationError("Answer path is already reserved by a pending question")
            }
            try ensureAbsent(answerURL)
            let staging = directory.appendingPathComponent(".staging-" + id.uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: staging) }
            try data.write(to: staging.appendingPathComponent("question.md"))
            try JSONEncoder().encode(record).write(to: staging.appendingPathComponent("request.json"))
            for name in ["question.md", "request.json"] {
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staging.appendingPathComponent(name).path)
            }
            try publish(staging, to: destination)
            return QueuedQuestion(id: id, question: content.question, context: content.context,
                                  answerURL: answerURL, createdAt: record.createdAt)
        }
    }

    public func pending() throws -> [QueuedQuestion] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .compactMap { url -> QueuedQuestion? in
                guard let id = UUID(uuidString: url.lastPathComponent),
                      !FileManager.default.fileExists(atPath: url.appendingPathComponent("completed").path),
                      let question = try? read(id), !isCompleted(question) else { return nil }
                return question
            }
            .sorted { $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt < $1.createdAt }
    }

    /// Publish the exact answer without clobbering any existing destination.
    /// The question remains pending on conflict, cancellation or write failure.
    public func answer(_ question: QueuedQuestion, text: String) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ConfigurationError("Answer must not be empty") }
        try withLock {
            let current = try read(question.id)
            guard current == question else { throw ConfigurationError("Question changed; reopen it before answering") }
            guard !isCompleted(current) else { throw ConfigurationError("Question is already answered") }
            let destination = current.answerURL
            try validateParent(destination)
            try ensureAbsent(destination)
            let temporary = destination.deletingLastPathComponent().appendingPathComponent(".voicehatch-answer-" + UUID().uuidString)
            // O_EXCL makes the temporary path private and unique.
            let fd = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw posixError("Cannot create temporary answer") }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer {
                try? handle.close()
                try? FileManager.default.removeItem(at: temporary)
            }
            try handle.write(contentsOf: Data((trimmed + "\n").utf8))
            try handle.synchronize()
            let info = try identity(temporary)
            let receipt = Receipt(device: Int64(info.st_dev), inode: UInt64(info.st_ino))
            try handle.close()
            let folder = requestDirectory(current.id)
            let receiptURL = folder.appendingPathComponent("submission.json")
            try JSONEncoder().encode(receipt).write(to: receiptURL, options: .atomic)
            do {
                try publish(temporary, to: destination)
            } catch {
                try? FileManager.default.removeItem(at: receiptURL)
                throw error
            }
            // An answer is already visible to the agent. A durable receipt
            // lets pending() recover even if this secondary marker fails.
            try? Data().write(to: folder.appendingPathComponent("completed"), options: .atomic)
        }
    }

    private func requestDirectory(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
    }

    private func read(_ id: UUID) throws -> QueuedQuestion {
        let folder = requestDirectory(id)
        let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: folder.appendingPathComponent("request.json")))
        guard record.id == id, record.outputPath.hasPrefix("/"),
              !record.outputPath.contains("\n"), !record.outputPath.contains("\r") else {
            throw ConfigurationError("Invalid queued question record")
        }
        let content = try Self.parse(Data(contentsOf: folder.appendingPathComponent("question.md")))
        return QueuedQuestion(id: id, question: content.question, context: content.context,
                              answerURL: URL(fileURLWithPath: record.outputPath), createdAt: record.createdAt)
    }

    private func isCompleted(_ question: QueuedQuestion) -> Bool {
        let folder = requestDirectory(question.id)
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent("completed").path) { return true }
        guard let receipt = try? JSONDecoder().decode(Receipt.self, from: Data(contentsOf: folder.appendingPathComponent("submission.json"))),
              let info = try? identity(question.answerURL) else { return false }
        return receipt.device == Int64(info.st_dev) && receipt.inode == UInt64(info.st_ino)
    }

    private func validateParent(_ destination: URL) throws {
        let parent = destination.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &isDirectory), isDirectory.boolValue,
              FileManager.default.isWritableFile(atPath: parent.path),
              parent.resolvingSymlinksInPath().path == parent.path else {
            throw ConfigurationError("Answer directory must exist and be writable: \(parent.path)")
        }
    }

    private func sameDestination(_ first: URL, _ second: URL) -> Bool {
        if first == second { return true }
        let a = first.deletingLastPathComponent(), b = second.deletingLastPathComponent()
        // macOS volumes are often case-insensitive. Compare directory identities
        // so alternate path spellings cannot reserve the same destination twice.
        guard let ai = try? identity(a), let bi = try? identity(b),
              ai.st_dev == bi.st_dev, ai.st_ino == bi.st_ino else { return false }
        let lhs = first.lastPathComponent.precomposedStringWithCanonicalMapping
        let rhs = second.lastPathComponent.precomposedStringWithCanonicalMapping
        if (try? a.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) == true {
            return lhs == rhs
        }
        return lhs.caseInsensitiveCompare(rhs) == .orderedSame
    }

    private func ensureAbsent(_ url: URL) throws {
        var info = stat()
        if lstat(url.path, &info) == 0 { throw ConfigurationError("Answer path already exists: \(url.path)") }
        guard errno == ENOENT else { throw posixError("Cannot inspect answer path") }
    }

    private func identity(_ url: URL) throws -> stat {
        var result = stat()
        guard lstat(url.path, &result) == 0 else { throw posixError("Cannot inspect file") }
        return result
    }

    /// Darwin's exclusive rename atomically publishes within a filesystem and
    /// fails if any file, directory or symlink already occupies the destination.
    private func publish(_ temporary: URL, to destination: URL) throws {
        guard renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw posixError("Cannot publish \(destination.lastPathComponent)")
        }
    }

    private func withLock<T>(_ operation: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lockURL = directory.appendingPathComponent(".lock")
        let fd = Darwin.open(lockURL.path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw posixError("Cannot open question queue lock") }
        defer { Darwin.close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw posixError("Cannot lock question queue") }
        defer { flock(fd, LOCK_UN) }
        return try operation()
    }

    private func posixError(_ message: String) -> ConfigurationError {
        ConfigurationError("\(message): \(String(cString: strerror(errno)))")
    }
}
