import AppKit
import Foundation
import VoiceHatchCore

private let usage = """
Usage:
  voicehatch profile init <name> [--app <application>]
  voicehatch config validate
  voicehatch config reload
  voicehatch ask <question.md> [--output <answer.md>]

Uses ~/.config/voicehatch or VOICEHATCH_CONFIG_DIR.
Profile init creates a YAML template without overwriting existing profiles.
Config reload validates all files and waits for confirmation from the running app.
Ask queues a Markdown question and prints the absolute expected answer path.
"""

private struct UsageError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private final class ReplyWaiter: NSObject {
    var response: Notification?
    @objc func receive(_ notification: Notification) {
        response = notification
    }
}

private func reload(_ store: ConfigurationStore) throws {
    _ = try store.validateExisting()
    guard !NSRunningApplication.runningApplications(withBundleIdentifier: ConfigurationReload.bundleIdentifier).isEmpty else {
        throw ConfigurationError("VoiceHatch is not running. Open the app to load the validated configuration.")
    }
    let center = DistributedNotificationCenter.default()
    let requestID = UUID().uuidString
    let waiter = ReplyWaiter()
    center.addObserver(waiter, selector: #selector(ReplyWaiter.receive(_:)),
                       name: ConfigurationReload.reply, object: requestID,
                       suspensionBehavior: .deliverImmediately)
    defer { center.removeObserver(waiter) }
    center.postNotificationName(ConfigurationReload.request, object: requestID,
                                userInfo: [ConfigurationReload.directoryKey: store.directory.standardizedFileURL.resolvingSymlinksInPath().path],
                                deliverImmediately: true)
    let deadline = Date().addingTimeInterval(5)
    while waiter.response == nil, Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    guard let response = waiter.response else {
        throw ConfigurationError("VoiceHatch did not acknowledge the reload. Configuration was validated but reload is unconfirmed.")
    }
    guard response.userInfo?[ConfigurationReload.successKey] as? Bool == true else {
        throw ConfigurationError(response.userInfo?[ConfigurationReload.errorKey] as? String ?? "VoiceHatch rejected the reload")
    }
    print("Configuration reloaded.")
}

private func run(_ args: [String]) throws {
    if args.isEmpty || args == ["--help"] || args == ["-h"] {
        print(usage)
        return
    }
    let store = ConfigurationStore()
    if args == ["config", "validate"] {
        let settings = try store.validateExisting()
        let count = settings.profiles.values.reduce(0) { $0 + $1.prompts.count }
        print("Valid configuration: \(settings.profiles.count) profiles, \(count) prompts.")
    } else if args == ["config", "reload"] {
        try reload(store)
    } else if args.first == "ask" {
        guard args.count == 2 || (args.count == 4 && args[2] == "--output") else {
            throw UsageError("Expected ask <question.md> [--output <answer.md>]")
        }
        let question = try QuestionQueue().enqueue(
            markdown: URL(fileURLWithPath: args[1]),
            output: args.count == 4 ? URL(fileURLWithPath: args[3]) : nil
        )
        DistributedNotificationCenter.default().postNotificationName(QuestionQueue.changed, object: nil, deliverImmediately: true)
        print(question.answerURL.path)
    } else if args.starts(with: ["profile", "init"]) {
        guard args.count == 3 || (args.count == 5 && args[3] == "--app") else {
            throw UsageError("Expected profile init <name> [--app <application>]")
        }
        let url = try store.initializeProfile(named: args[2], application: args.count == 5 ? args[4] : nil)
        print(url.path)
    } else {
        throw UsageError("Unknown command")
    }
}

do {
    try run(Array(CommandLine.arguments.dropFirst()))
} catch {
    FileHandle.standardError.write(Data(("voicehatch: \(error.localizedDescription)\n").utf8))
    if error is UsageError {
        FileHandle.standardError.write(Data((usage + "\n").utf8))
        exit(2)
    }
    exit(1)
}
