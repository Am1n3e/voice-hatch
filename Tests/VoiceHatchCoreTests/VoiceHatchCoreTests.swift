import AppKit
import AVFoundation
import Foundation
import VoiceHatchCore

private struct CheckFailure: Error, CustomStringConvertible {
    var description: String
}

private func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { throw CheckFailure(description: message) }
}

private func expectError(_ block: () throws -> Void, _ message: String) throws {
    do { try block() } catch { return }
    throw CheckFailure(description: message)
}

@main
struct VoiceHatchChecks {
    @MainActor
    static func main() async throws {
        if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--stream-test" {
            try await testRealStreaming(URL(fileURLWithPath: CommandLine.arguments[2]))
            return
        }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VoiceHatchChecks-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigurationStore(directory: directory)
        let fresh = try store.load()
        try expect(fresh.defaultProfileID == "general/dictation" && fresh.profileIDs == ["general/dictation", "normal", "slack/slack"], "New installations have Dictation as default, without Notes or Orca")
        // Extra prompts here exist only in the isolated test fixture, to
        // exercise adding and removing custom user-defined prompts.
        let generalURL = directory.appendingPathComponent("profiles/general.yaml")
        let generalProfile = ConfigurationStore.defaultProfiles["general"]!
        try (generalProfile + "  notes:\n    system: |\n      Test-only alternate cleanup prompt.\n").write(to: generalURL, atomically: true, encoding: .utf8)
        let defaults = try store.load()
        if CommandLine.arguments.contains("--cleanup-test") {
            let local = try ConfigurationStore().load()
            let result = try await OllamaCleaner().clean(
                "um hello team i will send the report tomorrow tomorrow",
                prompt: defaults.prompt(for: "slack/slack")!,
                configuration: local.config.cleanup)
            try expect(!result.isEmpty && result.lowercased().contains("report"), "Local Ollama cleanup returns transformed text")
            print("CLEANED: \(result)")
            print("PASS: actual local Ollama cleanup")
            let resultWithReference = try await OllamaCleaner().clean(
                "um we need to update the sdk for nexavault tomorrow",
                prompt: defaults.prompt(for: "general/dictation")!,
                reference: ProfileReference(vocabulary: ["NexaVault", "SDK"], abbreviations: ["SDK": "software development kit"], additional_info: ["NexaVault is a test project."]),
                configuration: local.config.cleanup)
            try expect(!resultWithReference.isEmpty && resultWithReference.lowercased().contains("nexavault"), "Ollama accepts structured profile data")
            print("REFERENCE CLEANED: \(resultWithReference)")
            print("PASS: actual local Ollama cleanup with reference data")
            return
        }
        let configURL = directory.appendingPathComponent("config.yaml")
        try expect(defaults.config.shortcut == "ctrl+alt+space", "Default shortcut")
        try expect(defaults.config.transcription.model == "parakeet-eou", "English streaming model")
        try expect(defaults.prompt(for: Settings.normalProfile) == nil && defaults.prompt(for: "general/dictation") != nil, "Normal has no prompt")
        try expect(Settings.profileLabel(Settings.normalProfile) == "No cleanup", "No cleanup is the display label for the unchanged normal configuration ID")
        let changed = ConfigurationStore.defaultConfig.replacingOccurrences(of: "max_duration_seconds: 300", with: "max_duration_seconds: 120")
        try changed.write(to: configURL, atomically: true, encoding: .utf8)
        try expect(try store.load().config.recording.max_duration_seconds == 120, "Configuration reload")
        try expect(try String(contentsOf: configURL, encoding: .utf8) == changed, "User edits preserved")
        print("PASS: YAML defaults, reload and preservation")

        for invalid in [
            changed.replacingOccurrences(of: "parakeet-eou", with: "parakeet-v3"),
            changed.replacingOccurrences(of: "parakeet-eou", with: "parakeet-v2")
        ] {
            try invalid.write(to: configURL, atomically: true, encoding: .utf8)
            try expectError({ _ = try store.load() }, "Invalid prompt or batch model must be rejected")
        }
        try ConfigurationStore.defaultConfig.write(to: configURL, atomically: true, encoding: .utf8)
        print("PASS: only English streaming model is accepted")

        try expect(try Shortcut.parse("ctrl+alt+space").display == "⌃⌥Space", "Default shortcut display")
        try expect(try Shortcut.parse("command+shift+m").display == "⇧⌘M", "Custom shortcut display")
        try expectError({ _ = try Shortcut.parse("space") }, "Unmodified key should fail")
        print("PASS: shortcut parsing")

        let recorder = FakeRecorder()
        let outputEnv = FakeOutputEnvironment(focused: "application-A:text-field-1")
        let controller = SessionController(transcriber: FakeTranscriber(), recorder: recorder, output: SafeTranscriptOutput(environment: outputEnv))
        controller.updateSettings(defaults)
        controller.selectProfile(Settings.normalProfile)
        controller.toggle()
        try await waitUntil { controller.state == .recording }
        try expect(!controller.canSubmitRecording, "Submit controls are disabled until recognition produces text")
        try recorder.emit()
        try await waitUntil { !controller.partialTranscript.isEmpty }
        try expect(controller.canSubmitRecording, "Submit controls enable when recognized text arrives")
        try expect(controller.partialTranscript == "Hello", "Partial should be visible before stop")
        try expect(controller.lastResult == nil, "Partial is not final output")
        try expect(outputEnv.clipboard == "previous clipboard" && outputEnv.pasted.isEmpty, "No output during streaming")
        try recorder.emit()
        try await waitUntil { controller.partialTranscript == "Hello streaming world" }
        controller.toggle()
        try expect(controller.state == .transcribing, "Stop finalizes the stream")
        try expect(!controller.canSubmitRecording, "Submit controls disable while finalizing")
        try await waitUntil { controller.state == .ready(.pasted) }
        try expect(controller.lastResult == "Hello streaming world.", "Full final text is preserved")
        try expect(outputEnv.clipboard == "Hello streaming world." && outputEnv.pasted == ["application-A:text-field-1"], "Full transcript copied first and pasted to captured field")
        try expect(controller.partialTranscript.isEmpty, "Preview clears after recording")
        controller.cancel()
        print("PASS: streaming partial updates and final result")

        let canceledRecorder = FakeRecorder()
        let cancelEnv = FakeOutputEnvironment(focused: "field")
        let canceled = SessionController(transcriber: FakeTranscriber(), recorder: canceledRecorder, output: SafeTranscriptOutput(environment: cancelEnv))
        canceled.updateSettings(defaults)
        canceled.start()
        try await waitUntil { canceled.state == .recording }
        try canceledRecorder.emit()
        try await waitUntil { !canceled.partialTranscript.isEmpty }
        canceled.cancel()
        try await Task.sleep(nanoseconds: 100_000_000)
        try expect(canceled.state == .idle && canceled.lastResult == nil && canceled.partialTranscript.isEmpty, "Cancellation must discard partials")
        try expect(cancelEnv.clipboard == "previous clipboard" && cancelEnv.pasted.isEmpty, "Canceled session leaves clipboard alone")
        print("PASS: stream cancellation")

        let silentRecorder = FakeRecorder(signal: false)
        let silentEnv = FakeOutputEnvironment(focused: "field")
        let silent = SessionController(transcriber: FakeTranscriber(), recorder: silentRecorder, output: SafeTranscriptOutput(environment: silentEnv))
        silent.updateSettings(defaults)
        silent.start()
        try await waitUntil { silent.state == .recording }
        silent.stop()
        try await waitUntil { silent.state == .error("No speech detected") }
        try expect(silent.lastResult == nil, "Silence must not deliver")
        try expect(silentEnv.clipboard == "previous clipboard" && silentEnv.pasted.isEmpty, "Silence leaves clipboard alone")
        silent.cancel()
        print("PASS: silent input")

        let emptyRecorder = FakeRecorder(signal: false)
        let emptyEnv = FakeOutputEnvironment(focused: "field")
        let emptyCleaner = FakeCleaner()
        let empty = SessionController(transcriber: FakeTranscriber(), recorder: emptyRecorder,
            output: SafeTranscriptOutput(environment: emptyEnv), cleaner: emptyCleaner)
        empty.updateSettings(defaults)
        empty.toggle()
        try await waitUntil { empty.state == .recording }
        try expect(!empty.canSubmitRecording, "Empty recording cannot submit")
        empty.toggle()
        try expect(empty.state == .idle && !emptyRecorder.started && emptyRecorder.stopCalls == 0, "Second shortcut cancels rather than finalizing empty audio")
        try await Task.sleep(nanoseconds: 100_000_000)
        try expect(empty.state == .idle && empty.lastResult == nil && empty.lastError == nil, "Empty shortcut cancellation produces no result or error")
        try expect(emptyEnv.clipboard == "previous clipboard" && emptyEnv.pasted.isEmpty && emptyCleaner.prompts.isEmpty, "Empty shortcut cancellation never cleans or delivers")
        empty.toggle()
        empty.toggle()
        try expect(empty.state == .idle && !emptyRecorder.started, "Shortcut also dismisses the widget while the model is loading")
        print("PASS: shortcut cancels empty and starting recordings")

        let failingRecorder = FakeRecorder()
        let failed = SessionController(transcriber: UnavailableTranscriber(), recorder: failingRecorder, output: SafeTranscriptOutput(environment: FakeOutputEnvironment()))
        failed.updateSettings(defaults)
        failed.start()
        try await waitUntil { failed.state == .error("Model loading failed") }
        try expect(!failingRecorder.started, "Microphone must not open when model preparation fails")
        failed.cancel()
        print("PASS: preparation failure")

        let scale: (String) -> Double = { Double($0.count) }
        try expect(TranscriptTail.fit("one two three four", maxWidth: 10, measure: scale) == "three four", "Latest whole words")
        try expect(TranscriptTail.fit("one two three four", maxWidth: 4, measure: scale) == "four", "Narrow latest word")
        try expect(TranscriptTail.fit("an extraordinary", maxWidth: 5, measure: scale) == "inary", "Overflowing single word")
        try expect(TranscriptTail.fit("", maxWidth: 10, measure: scale).isEmpty, "No words")
        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        let measured: (String) -> Double = { Double(($0 as NSString).size(withAttributes: [.font: font]).width) }
        let line = TranscriptTail.fit("The quick brown fox jumps over the lazy dog", maxWidth: 174, measure: measured)
        try expect(line.hasSuffix("lazy dog") && measured(line) <= 174, "Widget recent words fit measured width")
        print("PASS: width-adaptive transcript tail")
        let noField = FakeOutputEnvironment()
        let noFieldOutput = SafeTranscriptOutput(environment: noField)
        noFieldOutput.captureTarget()
        noField.focused = "a new field"
        let noFieldOutputResult = try await noFieldOutput.deliver("dictated text")
        try expect(noFieldOutputResult == .copied, "Only initial focus qualifies for paste")
        try expect(noField.clipboard == "dictated text" && noField.pasted.isEmpty, "No initial field means clipboard")
        try expect(noField.fallback == .noInitialTarget, "Missing target reason")
        print("PASS: no initial editable target")

        let changedField = FakeOutputEnvironment(focused: "field A")
        let changedOutput = SafeTranscriptOutput(environment: changedField)
        changedOutput.captureTarget()
        changedField.focused = "field B"
        let changedOutputResult = try await changedOutput.deliver("safe text")
        try expect(changedOutputResult == .copied, "Changed focus must not paste")
        try expect(changedField.clipboard == "safe text" && changedField.pasted.isEmpty, "Changed target falls back")
        try expect(changedField.fallback == .changedTarget, "Changed focus reason")
        print("PASS: changed focus falls back to clipboard")

        let rejected = FakeOutputEnvironment(focused: "field")
        rejected.pasteWorks = false
        let rejectedOutput = SafeTranscriptOutput(environment: rejected)
        rejectedOutput.captureTarget()
        let rejectedOutputResult = try await rejectedOutput.deliver("recoverable text")
        try expect(rejectedOutputResult == .copied, "Failed paste uses clipboard")
        try expect(rejected.clipboard == "recoverable text", "Full transcript retained after paste failure")
        try expect(rejected.fallback == .insertionFailed, "Paste rejection reason")
        print("PASS: failed paste fallback")

        let brokenClipboard = FakeOutputEnvironment(focused: "field")
        brokenClipboard.clipboardWorks = false
        let brokenOutput = SafeTranscriptOutput(environment: brokenClipboard)
        brokenOutput.captureTarget()
        var clipboardFailed = false
        do { _ = try await brokenOutput.deliver("text") } catch { clipboardFailed = true }
        try expect(clipboardFailed, "Clipboard failure surfaces an error")
        try expect(brokenClipboard.pasted.isEmpty, "Never paste stale clipboard content")
        print("PASS: clipboard write failure never pastes")

        let partialRecorder = FakeRecorder()
        let partialEnv = FakeOutputEnvironment(focused: "field")
        let partialSession = SessionController(transcriber: PartialFailureTranscriber(), recorder: partialRecorder, output: SafeTranscriptOutput(environment: partialEnv))
        partialSession.updateSettings(defaults)
        partialSession.start()
        try await waitUntil { partialSession.state == .recording }
        try partialRecorder.emit()
        try await waitUntil { partialSession.state == .ready(.copiedPartial) }
        try expect(partialSession.lastResult == "Recognized portion", "Recognized words recovered")
        try expect(partialEnv.clipboard == "Recognized portion" && partialEnv.pasted.isEmpty, "Partial failure only copies")
        partialSession.cancel()
        print("PASS: recognized partial recovered to clipboard")

        let profileRecorder = FakeRecorder()
        let profileController = SessionController(
            transcriber: FakeTranscriber(), recorder: profileRecorder,
            output: SafeTranscriptOutput(environment: FakeOutputEnvironment()))
        profileController.updateSettings(defaults)
        try expect(profileController.profileIDs == ["general/dictation", "normal", "general/notes", "slack/slack"], "Prompt names loaded from YAML")
        try expect(profileController.currentProfileID == "general/dictation", "Dictation selected by default")
        profileController.selectProfile("general/notes")
        try expect(profileController.currentProfileID == "general/notes", "Profile selectable before recording")
        try expect(profileController.currentProfilePrompt == defaults.prompt(for: "general/notes"), "Selection resolves the correct prompt")
        profileController.start()
        try await waitUntil { profileController.state == .recording }
        try expect(profileController.currentProfileID == "general/notes", "Recording preserves selected profile")
        profileController.selectProfile("general/dictation")
        try expect(profileController.currentProfilePrompt == defaults.prompt(for: "general/dictation"), "Can switch cleanup prompt while speaking")
        profileController.selectProfile("unknown")
        try expect(profileController.currentProfileID == "general/dictation", "Unknown profile ignored")
        let alternate = ConfigurationStore.defaultConfig.replacingOccurrences(of: "temperature: 0.0", with: "temperature: 0.5")
        try alternate.write(to: configURL, atomically: true, encoding: .utf8)
        profileController.updateSettings(try store.load())
        try expect(profileController.currentProfileID == "general/dictation", "Reload does not change active recording profile")
        profileController.stop()
        try expect(!profileController.canSelectProfile, "Finalizing locks profile")
        profileController.cancel()
        try expect(profileController.currentProfileID == "general/dictation", "Next recording resets to Dictation")
        print("PASS: cleanup prompt selection before and during dictation, session snapshot")

        let applicationRecorder = FakeRecorder()
        var sourceName: String? = "Slack"
        let appController = SessionController(
            transcriber: FakeTranscriber(), recorder: applicationRecorder,
            output: SafeTranscriptOutput(environment: FakeOutputEnvironment()),
            applicationName: { sourceName })
        appController.updateSettings(defaults)
        try expect(defaults.profile(forApplication: " slack ") == "slack/slack", "Application names matched case-insensitively")
        try expect(defaults.profile(forApplication: "Unknown") == nil, "Unmapped application has no mapping")
        appController.start()
        try await waitUntil { appController.state == .recording }
        try expect(appController.sourceApplicationName == "Slack", "App name captured independently of text field")
        try expect(appController.currentProfileID == "slack/slack", "Matched Slack prompt")
        try expect(appController.currentProfilePrompt == defaults.prompt(for: "slack/slack"), "Slack prompt resolved")
        sourceName = "Notes"
        try expect(appController.sourceApplicationName == "Slack" && appController.currentProfileID == "slack/slack", "Profile frozen to original source")
        appController.selectProfile("general/notes")
        try expect(appController.currentProfileID == "general/notes", "Mapped app manual override")
        appController.cancel()
        appController.start()
        try await waitUntil { appController.state == .recording }
        try expect(appController.sourceApplicationName == "Notes" && appController.currentProfileID == "general/dictation", "Unmapped app uses Dictation; Slack override was session-only")
        appController.cancel()
        print("PASS: application-specific prompt mapping and manual override")

        let slackURL = directory.appendingPathComponent("profiles/slack.yaml")
        let slackProfile = ConfigurationStore.defaultProfiles["slack"]!
        let invalidMapping = slackProfile.replacingOccurrences(of: "default_prompt: slack", with: "default_prompt: nonexistent")
        try invalidMapping.write(to: slackURL, atomically: true, encoding: .utf8)
        try expectError({ _ = try store.load() }, "Unknown profile default rejected")
        let multi = slackProfile + "  concise:\n    system: |\n      Make it concise.\n"
        try multi.write(to: slackURL, atomically: true, encoding: .utf8)
        let multiSettings = try store.load()
        try expect(multiSettings.profileIDs(forApplication: "Slack") == ["general/dictation", "normal", "general/notes", "slack/concise", "slack/slack"], "Multiple prompts in one app profile")
        try expect(multiSettings.profileIDs(forApplication: "Unknown") == ["general/dictation", "normal", "general/notes"], "Unmatched app sees shared prompts only")
        try expect(multiSettings.prompt(for: "slack/concise")?.contains("Make it concise.") == true, "Second prompt resolves")
        try slackProfile.write(to: slackURL, atomically: true, encoding: .utf8)
        // Removing a named prompt or an app file is sufficient; no central
        // mapping needs to be edited, unless the removed prompt is the default.
        try generalProfile.write(to: generalURL, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: slackURL)
        let removed = try store.load()
        try expect(removed.profileIDs == ["general/dictation", "normal"] && removed.profile(forApplication: "Slack") == nil, "Removed profiles disappear on reload")
        try (generalProfile + "  notes:\n    system: |\n      Test-only alternate cleanup prompt.\n").write(to: generalURL, atomically: true, encoding: .utf8)
        try slackProfile.write(to: slackURL, atomically: true, encoding: .utf8)
        let rawDefault = ConfigurationStore.defaultConfig.replacingOccurrences(of: "default_profile: general/dictation", with: "default_profile: normal")
        try rawDefault.write(to: configURL, atomically: true, encoding: .utf8)
        try expect(try store.load().defaultProfileID == "normal", "Global cleanup default is YAML-configurable")
        let missingDefault = rawDefault.replacingOccurrences(of: "default_profile: normal", with: "default_profile: general/nonexistent")
        try missingDefault.write(to: configURL, atomically: true, encoding: .utf8)
        try expectError({ _ = try store.load() }, "Missing configured default is rejected")
        try ConfigurationStore.defaultConfig.write(to: configURL, atomically: true, encoding: .utf8)
        print("PASS: application profile defaults, multiple prompts and removal")
        let normalRecorder = FakeRecorder()
        let normalEnv = FakeOutputEnvironment(focused: "field")
        let mockCleaner = FakeCleaner()
        let cleanupController = SessionController(
            transcriber: FakeTranscriber(), recorder: normalRecorder,
            output: SafeTranscriptOutput(environment: normalEnv), cleaner: mockCleaner)
        cleanupController.updateSettings(defaults)
        cleanupController.selectProfile(Settings.normalProfile)
        cleanupController.start()
        try await waitUntil { cleanupController.state == .recording }
        try normalRecorder.emit()
        try await waitUntil { !cleanupController.partialTranscript.isEmpty }
        try expect(mockCleaner.prompts.isEmpty, "No cleanup inference during recording")
        cleanupController.stop()
        try await waitUntil { cleanupController.state == .ready(.pasted) }
        try expect(mockCleaner.prompts.isEmpty && normalEnv.clipboard == "Hello streaming world.", "Normal bypasses cleaner entirely")
        cleanupController.cancel()
        print("PASS: Normal outputs original raw text with zero cleanup calls")

        cleanupController.selectProfile("general/notes")
        cleanupController.start()
        try await waitUntil { cleanupController.state == .recording }
        try normalRecorder.emit()
        cleanupController.stop()
        try await waitUntil { cleanupController.state == .ready(.pasted) }
        try expect(mockCleaner.prompts == [defaults.prompt(for: "general/notes")!], "Only chosen prompt invoked once")
        try expect(normalEnv.clipboard == "Cleaned text.", "Cleaned transcript delivered")
        cleanupController.cancel()
        try expect(cleanupController.currentProfileID == "general/dictation", "Profile choice does not leak into next dictation")
        cleanupController.start()
        try await waitUntil { cleanupController.state == .recording }
        try expect(cleanupController.currentProfileID == Settings.dictationProfile, "Dictation automatically selected for unmatched apps")
        try normalRecorder.emit()
        cleanupController.stop()
        try await waitUntil { cleanupController.state == .ready(.pasted) }
        try expect(mockCleaner.prompts.last == defaults.prompt(for: "general/dictation") && normalEnv.clipboard == "Cleaned text.", "Default Dictation actually invokes cleanup")
        cleanupController.cancel()
        print("PASS: selected prompt cleanup, default Dictation and one-shot selection")

        let mappedRecorder = FakeRecorder()
        let mappedEnv = FakeOutputEnvironment(focused: "field")
        let mappedCleaner = FakeCleaner()
        let mapped = SessionController(transcriber: FakeTranscriber(), recorder: mappedRecorder,
            output: SafeTranscriptOutput(environment: mappedEnv), cleaner: mappedCleaner, applicationName: { "Slack" })
        mapped.updateSettings(defaults)
        mapped.start()
        try await waitUntil { mapped.state == .recording }
        try expect(mapped.currentProfileID == "slack/slack", "Slack auto profile")
        try mappedRecorder.emit()
        mapped.stop()
        try await waitUntil { mapped.state == .ready(.pasted) }
        try expect(mappedCleaner.prompts == [defaults.prompt(for: "slack/slack")!], "Mapped prompt invokes local cleaner")
        mapped.cancel()
        mapped.start()
        try await waitUntil { mapped.state == .recording }
        mapped.selectProfile("normal")
        try mappedRecorder.emit()
        mapped.stop()
        try await waitUntil { mapped.state == .ready(.pasted) }
        try expect(mappedCleaner.prompts.count == 1 && mappedEnv.clipboard == "Hello streaming world.", "Normal manually overrides mapped prompt")
        mapped.cancel()
        print("PASS: app-selected cleanup and Normal override")

        let failureRecorder = FakeRecorder()
        let failureEnv = FakeOutputEnvironment(focused: "field")
        let failingCleaner = FakeCleaner(fail: true)
        let cleanupFailure = SessionController(transcriber: FakeTranscriber(), recorder: failureRecorder,
            output: SafeTranscriptOutput(environment: failureEnv), cleaner: failingCleaner)
        cleanupFailure.updateSettings(defaults)
        cleanupFailure.selectProfile("general/dictation")
        cleanupFailure.start()
        try await waitUntil { cleanupFailure.state == .recording }
        try failureRecorder.emit()
        cleanupFailure.stop()
        try await waitUntil { cleanupFailure.state == .ready(.copiedRaw) }
        try expect(failureEnv.clipboard == "Hello streaming world." && failureEnv.pasted.isEmpty, "Failure preserves raw transcript without pasting")
        cleanupFailure.cancel()
        print("PASS: cleanup failure copies raw text")

        let cleanupCancelRecorder = FakeRecorder()
        let cleanupCancelEnv = FakeOutputEnvironment(focused: "field")
        let delayedCleaner = FakeCleaner(delay: 500_000_000)
        let cleanupCancel = SessionController(transcriber: FakeTranscriber(), recorder: cleanupCancelRecorder,
            output: SafeTranscriptOutput(environment: cleanupCancelEnv), cleaner: delayedCleaner)
        cleanupCancel.updateSettings(defaults)
        cleanupCancel.selectProfile("general/notes")
        cleanupCancel.start()
        try await waitUntil { cleanupCancel.state == .recording }
        try cleanupCancelRecorder.emit()
        cleanupCancel.stop()
        try await waitUntil { cleanupCancel.state == .cleaning }
        try expect(!cleanupCancel.canSelectProfile, "Cleanup locks profile")
        cleanupCancel.cancel()
        try await Task.sleep(nanoseconds: 120_000_000)
        try expect(cleanupCancelEnv.clipboard == "previous clipboard" && cleanupCancelEnv.pasted.isEmpty, "Cancelled cleanup does not deliver text")
        print("PASS: cancellation during cleanup")

        let contextPolicy = defaults.promptDefinition(for: "slack/slack")!.context!
        let exampleMessages = (0..<12).map { CleanupContext.Message(author: "Author \($0)", text: "Message \($0)") }
        let bounded = CleanupContext.slackThread(exampleMessages, policy: contextPolicy)!
        try expect(bounded.messages.count == 8 && bounded.messages.first?.text == "Message 0" && bounded.messages.last?.text == "Message 11", "Thread context keeps first visible and latest messages")
        try expect(bounded.messages.reduce(0) { $0 + $1.text.count + ($1.author?.count ?? 0) } <= contextPolicy.max_chars, "Context character limit")
        print("PASS: bounded Slack thread context")

        let contextRecorder = FakeRecorder()
        let contextEnv = FakeOutputEnvironment(focused: "thread reply")
        let contextCleaner = FakeCleaner()
        let contextProvider = FakeContextProvider(context: bounded)
        let contextController = SessionController(transcriber: FakeTranscriber(), recorder: contextRecorder,
            output: SafeTranscriptOutput(environment: contextEnv), cleaner: contextCleaner,
            contextProvider: contextProvider, applicationName: { "Slack" })
        contextController.updateSettings(defaults)
        contextController.start()
        try await waitUntil { contextController.state == .recording }
        try expect(contextProvider.calls == 1 && contextController.contextMessageCount == 8, "Recording displays the bounded context message count")
        try contextRecorder.emit()
        contextController.stop()
        try await waitUntil { contextController.state == .ready(.pasted) }
        try expect(contextProvider.calls == 2 && contextCleaner.contexts == [bounded], "Selected Slack prompt receives revalidated thread context")
        try expect(contextController.contextMessageCount == 8, "Result retains context count")
        contextController.cancel()
        try expect(contextController.contextMessageCount == nil, "Dismissal clears context indicator")
        contextController.cancel()
        contextController.start()
        try await waitUntil { contextController.state == .recording }
        contextController.selectProfile("normal")
        try expect(contextController.contextMessageCount == nil, "Switching to Normal hides context immediately")
        contextController.selectProfile("slack/slack")
        try expect(contextController.contextMessageCount == 8, "Switching back restores the selected prompt context")
        contextController.selectProfile("normal")
        try contextRecorder.emit()
        contextController.stop()
        try await waitUntil { contextController.state == .ready(.pasted) }
        try expect(contextProvider.calls == 4 && contextCleaner.contexts.count == 1, "Normal bypasses context and model entirely at stop")
        contextController.cancel()
        contextController.selectProfile("normal")
        contextController.start()
        try await waitUntil { contextController.state == .recording }
        try expect(contextProvider.calls == 4 && contextController.contextMessageCount == nil, "Preselected Normal never collects context")
        contextController.cancel()

        // Revalidate the preview before cleanup, even if the context changes.
        contextController.start()
        try await waitUntil { contextController.state == .recording }
        try expect(contextController.contextMessageCount == 8, "Context indicator shows initial snapshot")
        contextProvider.context = nil
        try contextRecorder.emit()
        contextController.stop()
        try await waitUntil { contextController.state == .ready(.pasted) }
        try expect(contextController.contextMessageCount == nil && contextCleaner.contexts.last! == nil, "Lost context is removed from indicator and cleanup")
        contextController.cancel()
        print("PASS: contextual Slack cleanup, context indicator and Normal bypass")

        // The session's indicator is provider-driven rather than app-driven.
        let otherProvider = FakeContextProvider(context: bounded, application: "Another application")
        let other = SessionController(transcriber: FakeTranscriber(), recorder: FakeRecorder(),
            output: SafeTranscriptOutput(environment: FakeOutputEnvironment(focused: "editor")),
            cleaner: FakeCleaner(), contextProvider: otherProvider, applicationName: { "Another application" })
        other.updateSettings(defaults)
        other.start()
        try await waitUntil { other.state == .recording }
        try expect(other.contextMessageCount == nil && otherProvider.calls == 0, "Apps without context stay badge-free")
        other.cancel()
        other.selectProfile("slack/slack")
        other.start()
        try await waitUntil { other.state == .recording }
        try expect(other.contextMessageCount == 8, "Context indicator works independently of application name")
        other.cancel()
        print("PASS: application-independent context indicator")
        let interactiveRecorder = FakeRecorder()
        let interactiveEnv = FakeOutputEnvironment(focused: "original editor")
        let interactiveCleaner = FakeCleaner()
        let interactive = SessionController(
            transcriber: ScriptedTranscriber(["We should review the plan tomorrow.", "Make this a bullet point."]),
            recorder: interactiveRecorder,
            output: SafeTranscriptOutput(environment: interactiveEnv),
            cleaner: interactiveCleaner, applicationName: { "Orca" })
        interactive.updateSettings(defaults)
        interactive.start()
        try await waitUntil { interactive.state == .recording }
        interactive.selectProfile(Settings.normalProfile)
        try interactiveRecorder.emit()
        interactive.addInstruction()
        try await waitUntil { interactive.state == .recording && interactive.isRecordingInstruction }
        try expect(interactiveRecorder.started && interactiveCleaner.prompts.isEmpty && interactiveEnv.pasted.isEmpty && interactiveEnv.clipboard == "previous clipboard", "Add instruction starts the prompt without delivering the original")
        try expect(!interactive.canSelectProfile && interactive.currentProfileID == Settings.normalProfile, "Instruction stage locks and retains the selected profile")
        interactive.addInstruction()
        try expect(interactive.state == .recording && interactive.isRecordingInstruction, "Cannot request a nested instruction")
        try expect(interactive.partialTranscript.isEmpty, "Instruction recording starts with empty caption")
        try expect(!interactive.canSubmitRecording, "Instruction submission waits for new recognized text")
        try interactiveRecorder.emit()
        try await waitUntil { interactive.canSubmitRecording }
        interactive.toggle()
        try await waitUntil { interactive.state == .ready(.pasted) }
        try expect(interactiveCleaner.transcripts == ["We should review the plan tomorrow."] && interactiveCleaner.prompts.count == 1 && interactiveCleaner.prompts[0].hasPrefix("Make this a bullet point."), "Interactive sends original text and dictated instruction separately")
        try expect(interactiveEnv.pasted == ["original editor"] && !interactive.isRecordingInstruction, "Interactive delivers only after the instruction stage")
        interactive.cancel()
        print("PASS: two-stage interactive cleanup")

        let retryRecorder = FakeRecorder()
        let retryEnv = FakeOutputEnvironment(focused: "original editor")
        let retryCleaner = FakeCleaner()
        let retry = SessionController(transcriber: ScriptedTranscriber(["Original dictation", ""]),
            recorder: retryRecorder, output: SafeTranscriptOutput(environment: retryEnv), cleaner: retryCleaner)
        retry.updateSettings(defaults)
        retry.selectProfile(Settings.normalProfile)
        retry.start()
        try await waitUntil { retry.state == .recording }
        try retryRecorder.emit()
        retry.addInstruction()
        try await waitUntil { retry.state == .recording && retry.isRecordingInstruction }
        retryEnv.focused = "different editor"
        retry.stop()
        try await waitUntil { retry.state == .ready(.copiedRaw) }
        try expect(retryEnv.clipboard == "Original dictation" && retryEnv.pasted.isEmpty && retryCleaner.prompts.isEmpty, "Missing prompt copies original, never the instruction")
        retry.cancel()
        print("PASS: interactive missing instruction fallback")

        let movedRecorder = FakeRecorder()
        let movedEnv = FakeOutputEnvironment(focused: "original editor")
        let moved = SessionController(transcriber: ScriptedTranscriber(["Original", "Make it shorter"]),
            recorder: movedRecorder, output: SafeTranscriptOutput(environment: movedEnv), cleaner: FakeCleaner())
        moved.updateSettings(defaults)
        moved.selectProfile(Settings.normalProfile)
        moved.start()
        try await waitUntil { moved.state == .recording }
        try movedRecorder.emit()
        moved.addInstruction()
        try await waitUntil { moved.state == .recording && moved.isRecordingInstruction }
        movedEnv.focused = "different editor"
        try movedRecorder.emit()
        moved.stop()
        try await waitUntil { moved.state == .ready(.copied) }
        try expect(movedEnv.pasted.isEmpty && movedEnv.clipboard != "previous clipboard", "Original paste target retained across both stages")
        moved.cancel()
        print("PASS: interactive preserves original target")

        let cancelRecorder = FakeRecorder()
        let cancelInteractiveEnv = FakeOutputEnvironment(focused: "editor")
        let cancelCleaner = FakeCleaner()
        let cancelInteractive = SessionController(transcriber: ScriptedTranscriber(["Original"]),
            recorder: cancelRecorder, output: SafeTranscriptOutput(environment: cancelInteractiveEnv), cleaner: cancelCleaner)
        cancelInteractive.updateSettings(defaults)
        cancelInteractive.selectProfile(Settings.normalProfile)
        cancelInteractive.start()
        try await waitUntil { cancelInteractive.state == .recording }
        try cancelRecorder.emit()
        cancelInteractive.addInstruction()
        try await waitUntil { cancelInteractive.state == .recording && cancelInteractive.isRecordingInstruction }
        cancelInteractive.cancel()
        try expect(cancelInteractive.state == .idle && !cancelInteractive.isRecordingInstruction && cancelInteractiveEnv.clipboard == "previous clipboard" && cancelCleaner.prompts.isEmpty, "Cancel while recording instruction discards unfinished session")
        print("PASS: interactive cancellation")

        // Populate two isolated profile files; no test data is added to the
        // user's actual profiles. All prompts in one file share its reference.
        let generalReference = ProfileReference(vocabulary: ["NexaVault", "SwiftData"],
            abbreviations: ["SDK": "software development kit"], additional_info: ["NexaVault is a test project."])
        let slackReference = ProfileReference(vocabulary: ["ChannelOps"],
            abbreviations: ["ETA": "estimated time of arrival"], additional_info: ["ChannelOps is the test team."])
        let generalConfigured = generalProfile.replacingOccurrences(of: "vocabulary: []", with: "vocabulary: [NexaVault, SwiftData]")
            .replacingOccurrences(of: "abbreviations: {}", with: "abbreviations: {SDK: software development kit}")
            .replacingOccurrences(of: "additional_info: []", with: "additional_info: [NexaVault is a test project.]")
            + "  notes:\n    system: |\n      Test-only alternate cleanup prompt.\n"
        let slackConfigured = slackProfile.replacingOccurrences(of: "vocabulary: []", with: "vocabulary: [ChannelOps]")
            .replacingOccurrences(of: "abbreviations: {}", with: "abbreviations: {ETA: estimated time of arrival}")
            .replacingOccurrences(of: "additional_info: []", with: "additional_info: [ChannelOps is the test team.]")
        try generalConfigured.write(to: generalURL, atomically: true, encoding: .utf8)
        try slackConfigured.write(to: slackURL, atomically: true, encoding: .utf8)
        let referenceSettings = try store.load()
        try expect(referenceSettings.reference(for: "general/dictation") == generalReference && referenceSettings.reference(for: "general/notes") == generalReference, "References shared by all prompts in one profile")
        try expect(referenceSettings.reference(for: "slack/slack") == slackReference, "App-specific profile reference loaded")
        try expect(referenceSettings.reference(for: "normal") == nil && defaults.reference(for: "general/dictation") == nil, "Built-in and empty reference profiles have no extra payload")
        try expect(referenceSettings.prompt(for: "general/dictation") == defaults.prompt(for: "general/dictation"), "Editable system prompts remain separate from reference data")
        print("PASS: profile-level reference YAML")

        let input = CleanupInput(transcript: "Please update NexaVault.", context: bounded, reference: generalReference)
        let messages = try input.messages(prompt: "Clean up the text.")
        let payload = try JSONSerialization.jsonObject(with: Data(messages[1].content.utf8)) as! [String: Any]
        let encodedReference = payload["reference"] as? [String: Any]
        try expect(messages.map(\.role) == ["system", "user"] && !messages[0].content.contains("NexaVault"), "Reference content is not inserted into the system prompt")
        try expect(payload["transcript"] as? String == "Please update NexaVault." && payload["context"] != nil, "Transcript and app context remain distinct")
        try expect(encodedReference?["vocabulary"] as? [String] == generalReference.vocabulary && encodedReference?["abbreviations"] as? [String: String] == generalReference.abbreviations && encodedReference?["additional_info"] as? [String] == generalReference.additional_info, "Model user message includes all three structured reference fields")
        let plain = try CleanupInput(transcript: "Raw transcript", reference: ProfileReference()).messages(prompt: "Original prompt")
        try expect(plain[0].content == "Original prompt" && plain[1].content == "Raw transcript", "No reference or context preserves the original plain request")
        print("PASS: structured model request with reference and context")

        let referenceRecorder = FakeRecorder()
        let referenceCleaner = FakeCleaner()
        let referenceController = SessionController(transcriber: FakeTranscriber(), recorder: referenceRecorder,
            output: SafeTranscriptOutput(environment: FakeOutputEnvironment(focused: "editor")),
            cleaner: referenceCleaner, contextProvider: FakeContextProvider(context: bounded), applicationName: { "Slack" })
        referenceController.updateSettings(referenceSettings)
        referenceController.start()
        try await waitUntil { referenceController.state == .recording }
        // Reload cannot change data for an already active recording.
        referenceController.updateSettings(defaults)
        try referenceRecorder.emit()
        referenceController.stop()
        try await waitUntil { referenceController.state == .ready(.pasted) }
        try expect(referenceCleaner.references == [slackReference] && referenceCleaner.contexts == [bounded], "Selected Slack prompt gets its frozen reference plus thread context")
        referenceController.cancel()
        referenceController.updateSettings(referenceSettings)
        referenceController.start()
        try await waitUntil { referenceController.state == .recording }
        referenceController.selectProfile("general/dictation")
        try referenceRecorder.emit()
        referenceController.stop()
        try await waitUntil { referenceController.state == .ready(.pasted) }
        try expect(referenceCleaner.references.last! == generalReference && referenceCleaner.contexts.last! == nil, "Changing prompt switches to that profile's reference")
        referenceController.cancel()
        referenceController.selectProfile("normal")
        referenceController.start()
        try await waitUntil { referenceController.state == .recording }
        try referenceRecorder.emit()
        referenceController.stop()
        try await waitUntil { referenceController.state == .ready(.pasted) }
        try expect(referenceCleaner.references.count == 2, "No cleanup never calls the model with reference")
        referenceController.cancel()
        print("PASS: selected profile references, session snapshot and bypass")

        let generalChoice = fresh.profileOption(for: "general/dictation")
        let slackChoice = fresh.profileOption(for: "slack/slack")
        try expect(generalChoice.name == "Default" && generalChoice.id == "general/dictation" && generalChoice.relativePath == "profiles/general.yaml" && generalChoice.description == "Fix grammar, punctuation and fillers.", "Default label retains the existing prompt ID, relative file path and description")
        try expect(slackChoice.relativePath == "profiles/slack.yaml" && slackChoice.applicationName == "Slack", "App-specific profile path and configured application")
        try expect(generalChoice.applicationName == nil && fresh.profileOption(for: "normal").applicationName == nil, "Shared and built-in options have no app restriction")
        try expect(fresh.profileOption(for: "normal").relativePath == nil, "Built-in options do not invent file paths")
        let renamedURL = directory.appendingPathComponent("profiles/slack.yml")
        try FileManager.default.moveItem(at: slackURL, to: renamedURL)
        let renamedSettings = try store.load()
        try expect(renamedSettings.profileOption(for: "slack/slack").relativePath == "profiles/slack.yml", "Relative path preserves real YAML extension")
        try expect(renamedSettings.profileOption(for: "general/notes").relativePath == "profiles/general.yaml" && renamedSettings.profileOption(for: "general/notes").description == "Custom cleanup prompt.", "Prompts in one file share the path and old profiles get a fallback description")
        try FileManager.default.moveItem(at: renamedURL, to: slackURL)
        referenceController.updateSettings(renamedSettings)
        referenceController.start()
        try await waitUntil { referenceController.state == .recording }
        try expect(referenceController.profileOptions.first(where: { $0.id == "slack/slack" })?.relativePath == "profiles/slack.yml", "Active menu uses frozen metadata")
        referenceController.updateSettings(try store.load())
        try expect(referenceController.profileOptions.first(where: { $0.id == "slack/slack" })?.relativePath == "profiles/slack.yml", "Reload does not alter active menu's file path")
        referenceController.cancel()
        print("PASS: profile descriptions and relative configuration paths")

        let combinedRecorder = FakeRecorder()
        let combinedCleaner = FakeCleaner()
        let combined = SessionController(
            transcriber: ScriptedTranscriber(["We will discuss the plan tomorrow.", "Use two short bullet points."]),
            recorder: combinedRecorder, output: SafeTranscriptOutput(environment: FakeOutputEnvironment(focused: "editor")),
            cleaner: combinedCleaner, contextProvider: FakeContextProvider(context: bounded), applicationName: { "Slack" })
        combined.updateSettings(referenceSettings)
        combined.start()
        try await waitUntil { combined.state == .recording }
        try expect(combined.currentProfileID == "slack/slack" && !combined.profileIDs.contains("interactive"), "Interactive is an action, not a profile")
        try combinedRecorder.emit()
        combined.addInstruction()
        try await waitUntil { combined.state == .recording && combined.isRecordingInstruction }
        try expect(combined.currentProfileID == "slack/slack" && combinedCleaner.prompts.isEmpty, "Original profile retained through instruction capture")
        try combinedRecorder.emit()
        combined.stop()
        try await waitUntil { combined.state == .ready(.pasted) }
        try expect(combinedCleaner.transcripts == ["We will discuss the plan tomorrow."] &&
                   combinedCleaner.prompts.count == 1 &&
                   combinedCleaner.prompts[0].hasPrefix(referenceSettings.prompt(for: "slack/slack")!) &&
                   combinedCleaner.prompts[0].contains("Use two short bullet points.") &&
                   combinedCleaner.prompts[0].contains("takes precedence"), "Spoken instruction augments the selected profile and takes precedence for formatting")
        try expect(combinedCleaner.references == [slackReference] && combinedCleaner.contexts == [bounded], "Reference and thread context retained for custom instruction")
        combined.cancel()
        print("PASS: add instruction to selected profile, keeping its reference and context")

        let pausedRecorder = FakeRecorder()
        let pausedCleaner = FakeCleaner()
        let pausedEnv = FakeOutputEnvironment(focused: "editor")
        let pausedSession = SessionController(transcriber: FakeTranscriber(), recorder: pausedRecorder,
            output: SafeTranscriptOutput(environment: pausedEnv), cleaner: pausedCleaner)
        pausedSession.updateSettings(defaults)
        pausedSession.selectProfile(Settings.normalProfile)
        pausedSession.start()
        try await waitUntil { pausedSession.state == .recording }
        try pausedRecorder.emit()
        try await waitUntil { pausedSession.partialTranscript == "Hello" }
        pausedSession.toggleMicrophonePause()
        try expect(pausedSession.isMicrophonePaused && pausedRecorder.paused && pausedSession.state == .recording && pausedSession.levels.allSatisfy { $0 == 0 }, "Pause stops capture and meter without ending the session")
        let elapsedBeforePause = pausedSession.elapsed
        try pausedRecorder.emit()
        try await Task.sleep(nanoseconds: 180_000_000)
        try expect(pausedSession.partialTranscript == "Hello" && pausedSession.elapsed == elapsedBeforePause && pausedCleaner.prompts.isEmpty, "Paused speech and time are excluded")
        pausedRecorder.resumeFails = true
        pausedSession.toggleMicrophonePause()
        try expect(pausedSession.isMicrophonePaused && pausedRecorder.paused && pausedSession.lastError != nil, "Failed resume remains safely paused")
        pausedRecorder.resumeFails = false
        pausedSession.toggleMicrophonePause()
        try expect(!pausedSession.isMicrophonePaused && !pausedRecorder.paused, "Resume reopens the same stream")
        try pausedRecorder.emit()
        try await waitUntil { pausedSession.partialTranscript == "Hello streaming world" }
        pausedSession.toggleMicrophonePause()
        pausedSession.stop()
        try await waitUntil { pausedSession.state == .ready(.pasted) }
        try expect(pausedEnv.clipboard == "Hello streaming world." && pausedCleaner.prompts.isEmpty && !pausedSession.isMicrophonePaused, "Submitting while paused preserves accumulated raw dictation")
        pausedSession.cancel()
        print("PASS: pause, resume and submit preserving the same recording")

        let pausePromptRecorder = FakeRecorder()
        let pausePromptCleaner = FakeCleaner()
        let pausePrompt = SessionController(transcriber: ScriptedTranscriber(["Original", "Make it concise."]),
            recorder: pausePromptRecorder, output: SafeTranscriptOutput(environment: FakeOutputEnvironment(focused: "editor")), cleaner: pausePromptCleaner)
        pausePrompt.updateSettings(defaults)
        pausePrompt.start()
        try await waitUntil { pausePrompt.state == .recording }
        try pausePromptRecorder.emit()
        pausePrompt.toggleMicrophonePause()
        pausePrompt.addInstruction()
        try await waitUntil { pausePrompt.state == .recording && pausePrompt.isRecordingInstruction }
        try expect(!pausePrompt.isMicrophonePaused && !pausePromptRecorder.paused, "Explicit submit with instruction starts a new active recording")
        try pausePromptRecorder.emit()
        pausePrompt.toggleMicrophonePause()
        pausePrompt.stop()
        try await waitUntil { pausePrompt.state == .ready(.pasted) }
        try expect(pausePromptCleaner.transcripts == ["Original"] && pausePromptCleaner.prompts[0].contains("Make it concise."), "Submitting a paused instruction retains both segments")
        pausePrompt.cancel()
        print("PASS: pause works in both dictation and spoken instruction stages")

        let migrationLegacy = directory.appendingPathComponent("legacy-config", isDirectory: true)
        let migrationDestination = directory.appendingPathComponent(".config/voicehatch", isDirectory: true)
        _ = try ConfigurationStore(directory: migrationLegacy).load()
        let legacyConfig = migrationLegacy.appendingPathComponent("config.yaml")
        let customized = ConfigurationStore.defaultConfig.replacingOccurrences(of: "max_duration_seconds: 300", with: "max_duration_seconds: 180")
        try customized.write(to: legacyConfig, atomically: true, encoding: .utf8)
        let backupName = "profiles/custom.yaml.disabled"
        try "Preserved backup".write(to: migrationLegacy.appendingPathComponent(backupName), atomically: true, encoding: .utf8)
        let migrationStore = ConfigurationStore(directory: migrationDestination, legacyDirectory: migrationLegacy)
        let migrated = try migrationStore.load()
        try expect(migrated.config.recording.max_duration_seconds == 180 && migrated.profileOption(for: "general/dictation").relativePath == "profiles/general.yaml", "Migrated settings and profiles resolve in the new home")
        try expect(try Data(contentsOf: migrationDestination.appendingPathComponent("config.yaml")) == Data(contentsOf: legacyConfig), "Migration preserves YAML bytes")
        try expect(try String(contentsOf: migrationDestination.appendingPathComponent(backupName), encoding: .utf8) == "Preserved backup", "Migration preserves ignored backups")
        try ConfigurationStore.defaultConfig.write(to: legacyConfig, atomically: true, encoding: .utf8)
        try expect(try migrationStore.load().config.recording.max_duration_seconds == 180, "Reload never overwrites the new home with legacy data")
        print("PASS: config-home migration preserves files and never overwrites the new home")

        let cliDirectory = directory.appendingPathComponent("cli-config", isDirectory: true)
        let cliStore = ConfigurationStore(directory: cliDirectory)
        try expectError({ _ = try cliStore.validateExisting() }, "Validation must fail on missing config")
        try expect(!FileManager.default.fileExists(atPath: cliDirectory.path), "Validation never creates files")
        try expectError({ _ = try cliStore.initializeProfile(named: "../escape") }, "Unsafe profile name rejected")
        try expect(!FileManager.default.fileExists(atPath: cliDirectory.path), "Invalid name never initializes config")
        let sharedURL = try cliStore.initializeProfile(named: "writing")
        let appURL = try cliStore.initializeProfile(named: "editor", application: "Editor: # special")
        let cliSettings = try cliStore.validateExisting()
        try expect(cliSettings.profiles["editor"]?.app == "Editor: # special", "Application names are safely serialized")
        try expect(cliSettings.profileIDs(forApplication: "Editor: # special").contains("editor/cleanup"), "App profile appears only for its application")
        try expect(!cliSettings.profileIDs(forApplication: "Other").contains("editor/cleanup"), "App profile is hidden elsewhere")
        try expect(cliSettings.defaultProfileID == "general/dictation" && cliSettings.profile(forApplication: "Editor: # special") == nil, "Scaffolding does not change defaults")
        let originalShared = try Data(contentsOf: sharedURL)
        try expectError({ _ = try cliStore.initializeProfile(named: "writing") }, "Existing profiles must never be overwritten")
        try expect(try Data(contentsOf: sharedURL) == originalShared, "Existing YAML remains intact")
        try expectError({ _ = try cliStore.initializeProfile(named: "duplicate", application: "EDITOR: # SPECIAL") }, "Duplicate app rejected before writing")
        try expect(!FileManager.default.fileExists(atPath: cliDirectory.appendingPathComponent("profiles/duplicate.yaml").path), "Invalid candidate is not written")
        try "version: invalid\n".write(to: appURL, atomically: true, encoding: .utf8)
        try expectError({ _ = try cliStore.validateExisting() }, "Invalid YAML schema rejected")
        try expectError({ _ = try cliStore.initializeProfile(named: "new") }, "Invalid existing configuration blocks profile creation")
        try expect(!FileManager.default.fileExists(atPath: cliDirectory.appendingPathComponent("profiles/new.yaml").path), "Invalid config remains untouched")
        print("PASS: read-only config validation and safe profile initialization")

        let queue = QuestionQueue(directory: directory.appendingPathComponent("questions", isDirectory: true))
        let questionInput = directory.appendingPathComponent("question.md")
        let markdown = "---\nquestion: Which approach should we use?\n---\n\n## Context\nUse the existing service.\n"
        try "No front matter".write(to: questionInput, atomically: true, encoding: .utf8)
        try expectError({ _ = try queue.enqueue(markdown: questionInput) }, "Missing front matter rejected")
        try expect(!FileManager.default.fileExists(atPath: queue.directory.path), "Invalid question creates no queue")
        try markdown.replacingOccurrences(of: "---\nquestion:", with: "---\nversion: 2\nquestion:").write(to: questionInput, atomically: true, encoding: .utf8)
        try expectError({ _ = try queue.enqueue(markdown: questionInput) }, "Unsupported version rejected")
        try "---\nquestion: '   '\n---\n".write(to: questionInput, atomically: true, encoding: .utf8)
        try expectError({ _ = try queue.enqueue(markdown: questionInput) }, "Empty question rejected")
        try markdown.write(to: questionInput, atomically: true, encoding: .utf8)
        let question = try queue.enqueue(markdown: questionInput)
        try expect(try queue.pending() == [question], "Question survives disk reload")
        try expect(question.context == "## Context\nUse the existing service.", "Markdown context preserved")
        try expect(!FileManager.default.fileExists(atPath: question.answerURL.path), "Enqueue never creates answer")
        try "Different source".write(to: questionInput, atomically: true, encoding: .utf8)
        try expect(try queue.pending() == [question], "Queued question is an immutable snapshot")
        try markdown.replacingOccurrences(of: "---\nquestion:", with: "---\nversion: 1\nquestion:").write(to: questionInput, atomically: true, encoding: .utf8)
        let custom = directory.appendingPathComponent("custom-answer.md")
        let otherQuestion = try queue.enqueue(markdown: questionInput, output: custom)
        try expect(try queue.pending().contains(otherQuestion), "Legacy versioned questions remain readable")
        try expect(otherQuestion.answerURL.path == custom.resolvingSymlinksInPath().path, "Explicit answer path resolved")
        try expectError({ _ = try queue.enqueue(markdown: questionInput, output: custom) }, "Pending destination reserved")
        if (try directory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])).volumeSupportsCaseSensitiveNames == false {
            try expectError({ _ = try queue.enqueue(markdown: questionInput, output: directory.appendingPathComponent("CUSTOM-ANSWER.MD")) }, "Case-insensitive destination aliases are reserved")
        }
        try expectError({ _ = try queue.enqueue(markdown: questionInput, output: directory.appendingPathComponent("missing/answer.md")) }, "Missing destination directory rejected")
        try expectError({ _ = try queue.enqueue(markdown: questionInput, output: questionInput) }, "Existing source cannot be overwritten")
        let dangling = directory.appendingPathComponent("dangling.md")
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: directory.appendingPathComponent("not-there"))
        try expectError({ _ = try queue.enqueue(markdown: questionInput, output: dangling) }, "Existing dangling symlink is not overwritten")
        print("PASS: Markdown validation, persistent queue, explicit output and destination reservation")

        try "Unrelated existing file".write(to: custom, atomically: true, encoding: .utf8)
        try expectError({ try queue.answer(otherQuestion, text: "User answer") }, "A file created after enqueue is not overwritten")
        try expect(try String(contentsOf: custom, encoding: .utf8) == "Unrelated existing file", "Existing output remains unchanged")
        try expect(try queue.pending().contains(otherQuestion), "An unrelated file is not considered an answer")
        try FileManager.default.removeItem(at: custom)
        try queue.answer(otherQuestion, text: "Use OAuth.")
        try expect(try String(contentsOf: custom, encoding: .utf8) == "Use OAuth.\n", "Completed external answer is complete Markdown")
        try expectError({ try queue.answer(otherQuestion, text: "Overwrite") }, "Answer cannot be submitted twice")
        try expect(try queue.pending() == [question], "Answer publication removes pending question")
        let marker = queue.directory.appendingPathComponent(otherQuestion.id.uuidString.lowercased()).appendingPathComponent("completed")
        try FileManager.default.removeItem(at: marker)
        try expect(try queue.pending() == [question], "Durable receipt recovers publication after an interruption")
        print("PASS: atomic no-clobber publication, collision recovery and completion receipt")

        let questionRecorder = FakeRecorder()
        let questionOutputEnv = FakeOutputEnvironment(focused: "editor")
        let questionOutput = SafeTranscriptOutput(environment: questionOutputEnv)
        let questionCleaner = FakeCleaner()
        let answerSession = SessionController(transcriber: FakeTranscriber(), recorder: questionRecorder, output: questionOutput,
                                              cleaner: questionCleaner, questionQueue: queue)
        answerSession.updateSettings(fresh)
        answerSession.openQuestion(question)
        try expect(answerSession.state == .awaitingAnswer && answerSession.isQuestionSession && !questionRecorder.started && questionOutput.capturedTarget == nil, "Opening a question does not activate microphone or capture paste target")
        answerSession.start()
        try await waitUntil { answerSession.state == .recording }
        try expect(answerSession.currentProfileID == Settings.normalProfile && !answerSession.canSelectProfile, "Answer is verbatim, without context cleanup")
        try questionRecorder.emit()
        answerSession.cancel()
        try expect(try queue.pending() == [question], "Canceled answer remains pending")
        try expect(!FileManager.default.fileExists(atPath: question.answerURL.path), "Cancel creates no answer file")
        answerSession.openQuestion(question)
        answerSession.start()
        try await waitUntil { answerSession.state == .recording }
        try questionRecorder.emit()
        answerSession.stop()
        try await waitUntil { answerSession.state == .ready(.answered) }
        try expect(answerSession.isQuestionSession && answerSession.activeQuestion == nil, "Answer feedback retains question identity without retaining the answered request")
        try expect(try String(contentsOf: question.answerURL, encoding: .utf8) == "Hello streaming world.\n", "Explicit submission writes answer")
        try expect(questionOutputEnv.clipboard == "previous clipboard" && questionOutputEnv.pasted.isEmpty && questionCleaner.prompts.isEmpty, "Agent answer never touches clipboard, paste or cleanup")
        try expect(try queue.pending().isEmpty, "Answered question removed from queue")
        answerSession.cancel()
        try expect(!answerSession.isQuestionSession, "Closing answer feedback clears question identity")
        print("PASS: explicit spoken question answer, cancellation and separate output routing")

        let interrupted = try queue.enqueue(markdown: questionInput)
        let interruptedRecorder = FakeRecorder()
        let interruptedEnv = FakeOutputEnvironment()
        let interruptedSession = SessionController(transcriber: PartialFailureTranscriber(), recorder: interruptedRecorder,
                                                   output: SafeTranscriptOutput(environment: interruptedEnv), questionQueue: queue)
        interruptedSession.updateSettings(fresh)
        interruptedSession.openQuestion(interrupted)
        interruptedSession.start()
        try await waitUntil { interruptedSession.state == .recording }
        try interruptedRecorder.emit()
        try await waitUntil { if case .error = interruptedSession.state { return true }; return false }
        try expect(try queue.pending().contains(interrupted), "Recognition failure leaves question pending")
        try expect(!FileManager.default.fileExists(atPath: interrupted.answerURL.path) && interruptedEnv.clipboard == "previous clipboard", "No partial answer publication or clipboard leak")
        interruptedSession.cancel()
        print("PASS: partial question recognition never publishes an answer")

        print("All 42 checks passed.")
    }

    @MainActor
    private static func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw CheckFailure(description: "Timed out waiting for session state")
    }

    /// Send a local audio file in the same small, ordered buffers used by the
    /// microphone. Verify that partial text arrives before end-of-stream.
    @MainActor
    private static func testRealStreaming(_ url: URL) async throws {
        let transcriber = FluidTranscriber()
        print("Preparing English streaming model…")
        try await transcriber.prepare()
        let file = try AVAudioFile(forReading: url)
        let (stream, continuation) = AudioChunks.makeStream(bufferingPolicy: .bufferingOldest(128))
        let frameCount = AVAudioFrameCount(file.processingFormat.sampleRate * 0.08)
        var feeding = true
        var partialWhileFeeding = false
        var lastPartial = ""
        let producer = Task { @MainActor in
            do {
                while file.framePosition < file.length {
                    guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount) else {
                        throw CheckFailure(description: "Could not allocate sample")
                    }
                    try file.read(into: buffer, frameCount: frameCount)
                    guard buffer.frameLength > 0 else { break }
                    continuation.yield(try AudioChunk(copying: buffer))
                    // Real-time pacing to exercise live recognition rather than a whole-file batch.
                    try await Task.sleep(nanoseconds: 80_000_000)
                }
                feeding = false
                continuation.finish()
            } catch {
                feeding = false
                continuation.finish(throwing: error)
            }
        }
        defer { producer.cancel() }
        let result = try await transcriber.transcribe(stream) { text in
            if feeding && !text.isEmpty { partialWhileFeeding = true }
            if text != lastPartial { print("PARTIAL: \(text)"); lastPartial = text }
        }
        print("FINAL: \(result)")
        try expect(partialWhileFeeding, "Expected partial results while audio was arriving")
        try expect(!result.isEmpty, "Expected final text")
        print("PASS: genuine incremental transcription")
    }
}

@MainActor
private final class FakeRecorder: RecordingSource {
    private var continuation: AudioChunks.Continuation?
    let hasSignal: Bool
    private(set) var started = false
    private(set) var stopCalls = 0
    private(set) var paused = false
    var resumeFails = false
    init(signal: Bool = true) { hasSignal = signal }
    func start(inputDevice: String) async throws -> AudioChunks {
        started = true
        paused = false
        let (stream, continuation) = AudioChunks.makeStream()
        self.continuation = continuation
        return stream
    }
    func emit() throws {
        guard !paused else { return }
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600)!
        buffer.frameLength = 1600
        continuation?.yield(try AudioChunk(copying: buffer))
    }
    func pause() { paused = true }
    func resume() throws {
        if resumeFails { throw ConfigurationError("Resume failed") }
        paused = false
    }
    private func endCapture() { continuation?.finish(); continuation = nil; started = false; paused = false }
    func stop() { stopCalls += 1; endCapture() }
    func cancel() { endCapture() }
    func meter() -> [Double] { Array(repeating: 0.5, count: 23) }
}

private struct FakeTranscriber: StreamingTranscriber {
    func prepare() async throws {}
    func transcribe(_ chunks: AudioChunks, partial: @escaping @MainActor @Sendable (String) -> Void) async throws -> String {
        var count = 0
        for try await _ in chunks {
            try Task.checkCancellation()
            count += 1
            await partial(count == 1 ? "Hello" : "Hello streaming world")
        }
        try Task.checkCancellation()
        return count == 0 ? "" : "Hello streaming world."
    }
}

private actor ScriptedTranscriber: StreamingTranscriber {
    private var scripts: [String]
    init(_ scripts: [String]) { self.scripts = scripts }
    func prepare() async throws {}
    func transcribe(_ chunks: AudioChunks, partial: @escaping @MainActor @Sendable (String) -> Void) async throws -> String {
        let text = scripts.isEmpty ? "" : scripts.removeFirst()
        for try await _ in chunks {
            try Task.checkCancellation()
            await partial(text)
        }
        try Task.checkCancellation()
        return text
    }
}

private struct UnavailableTranscriber: StreamingTranscriber {
    func prepare() async throws { throw CheckFailure(description: "Model unavailable") }
    func transcribe(_ chunks: AudioChunks, partial: @escaping @MainActor @Sendable (String) -> Void) async throws -> String { "" }
}

@MainActor
private final class FakeOutputEnvironment: TextOutputEnvironment {
    var focused: String?
    var clipboard = "previous clipboard"
    var pasted: [String] = []
    var pasteWorks = true
    var fallback: PasteFallback?
    var clipboardWorks = true
    init(focused: String? = nil) { self.focused = focused }
    func focusedEditableTarget() -> String? { focused }
    func reportFallback(_ reason: PasteFallback) { fallback = reason }
    func writeClipboard(_ text: String) throws {
        guard clipboardWorks else { throw CheckFailure(description: "Clipboard unavailable") }
        clipboard = text
    }
    func postPaste(to target: String, text: String) async -> Bool {
        guard pasteWorks else { return false }
        pasted.append(target)
        return true
    }
}

private struct PartialFailureTranscriber: StreamingTranscriber {
    func prepare() async throws {}
    func transcribe(_ chunks: AudioChunks, partial: @escaping @MainActor @Sendable (String) -> Void) async throws -> String {
        for try await _ in chunks {
            await partial("Recognized portion")
            throw CheckFailure(description: "Streaming interrupted")
        }
        return ""
    }
}

@MainActor
private final class FakeCleaner: TextCleaner {
    private(set) var prompts: [String] = []
    private(set) var transcripts: [String] = []
    private(set) var contexts: [CleanupContext?] = []
    private(set) var references: [ProfileReference?] = []
    let fail: Bool
    let delay: UInt64
    init(fail: Bool = false, delay: UInt64 = 0) { self.fail = fail; self.delay = delay }
    func clean(_ transcript: String, prompt: String, context: CleanupContext?, reference: ProfileReference?, configuration: Configuration.Cleanup) async throws -> String {
        prompts.append(prompt)
        transcripts.append(transcript)
        contexts.append(context)
        references.append(reference)
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        if fail { throw ConfigurationError("Simulated cleanup failure") }
        return "Cleaned text."
    }
}

@MainActor
private final class FakeContextProvider: CleanupContextProvider {
    var context: CleanupContext?
    let supportedApplication: String
    private(set) var calls = 0
    init(context: CleanupContext?, application: String = "Slack") {
        self.context = context
        self.supportedApplication = application
    }
    func capture(policy: ContextPolicy, application: String?) -> CleanupContext? {
        calls += 1
        return application == supportedApplication ? context : nil
    }
}
