import Combine
import Foundation

public enum SessionState: Equatable {
    case idle, awaitingAnswer, preparing, recording, loadingModel, transcribing, cleaning, ready(DeliveryOutcome), error(String)
    public var active: Bool {
        switch self {
        case .preparing, .recording, .loadingModel, .transcribing, .cleaning: return true
        default: return false
        }
    }
}

public protocol StreamingTranscriber {
    func prepare() async throws
    func transcribe(_ chunks: AudioChunks, partial: @escaping @MainActor @Sendable (String) -> Void) async throws -> String
}

@MainActor
public final class SessionController: ObservableObject {
    @Published public private(set) var state: SessionState = .idle
    @Published public private(set) var elapsed: TimeInterval = 0
    @Published public private(set) var levels: [Double] = Array(repeating: 0, count: 23)
    @Published public private(set) var partialTranscript = ""
    @Published public private(set) var lastResult: String?
    @Published public private(set) var lastError: String?
    @Published public private(set) var settings: Settings?
    @Published public private(set) var selectedProfileID: String?
    @Published public private(set) var sessionProfileID: String?
    @Published public private(set) var sourceApplicationName: String?
    /// Only metadata is exposed to the recording widget, never context text.
    @Published public private(set) var contextMessageCount: Int?
    @Published public private(set) var isRecordingInstruction = false
    @Published public private(set) var isMicrophonePaused = false
    @Published public private(set) var activeQuestion: QueuedQuestion?
    /// Retain the question identity through the brief delivery feedback even
    /// after the answered request has been removed from the active queue.
    @Published public private(set) var isQuestionSession = false
    private var answerSubmitted = false
    private var interactiveTranscript: String?
    private var advanceToInstruction = false
    private var sessionSettings: Settings?
    private var sessionContext: CleanupContext?
    private var sessionSelectedText: String?

    /// During an active recording, use the session's original prompt file;
    /// configuration reloads and removed profiles only affect future sessions.
    public var currentProfileID: String? {
        state.active ? sessionProfileID : (selectedProfileID ?? settings?.defaultProfileID)
    }
    public var profileIDs: [String] {
        if state.active, let sessionSettings {
            var choices = sessionSettings.profileIDs(forApplication: sourceApplicationName)
            // Retain an explicit preselected prompt even when it is not app-specific.
            if let selected = sessionProfileID, !choices.contains(selected) { choices.append(selected) }
            return choices
        }
        return settings?.profileIDs ?? []
    }
    public var profileOptions: [ProfileOption] {
        guard let activeSettings = state.active ? sessionSettings : settings else { return [] }
        return profileIDs.map { activeSettings.profileOption(for: $0) }
    }

    public var currentProfilePrompt: String? {
        guard let id = currentProfileID else { return nil }
        return (state.active ? sessionSettings : settings)?.prompt(for: id)
    }
    public var canSelectProfile: Bool {
        activeQuestion == nil && !isRecordingInstruction && state != .transcribing && state != .cleaning && !profileIDs.isEmpty
    }
    public var canSubmitRecording: Bool {
        state == .recording && !partialTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private let transcriber: StreamingTranscriber
    private let recorder: RecordingSource
    private let output: TranscriptOutput
    private let cleaner: TextCleaner
    private let contextProvider: CleanupContextProvider
    private let applicationName: @MainActor () -> String?
    private let questionQueue: QuestionQueue?
    private var task: Task<Void, Never>?
    private var meterTask: Task<Void, Never>?
    private var sessionID = UUID()

    public init(transcriber: StreamingTranscriber, recorder: RecordingSource, output: TranscriptOutput,
                cleaner: TextCleaner = OllamaCleaner(),
                contextProvider: CleanupContextProvider? = nil,
                questionQueue: QuestionQueue? = nil,
                applicationName: @escaping @MainActor () -> String? = { nil }) {
        self.transcriber = transcriber
        self.recorder = recorder
        self.output = output
        self.cleaner = cleaner
        self.contextProvider = contextProvider ?? NoCleanupContext()
        self.applicationName = applicationName
        self.questionQueue = questionQueue
    }

    /// Opening a question does not start the microphone. Closing it leaves the
    /// request pending, and only an explicit recording submission can answer it.
    public func openQuestion(_ question: QueuedQuestion) {
        guard !state.active, questionQueue != nil else { return }
        cancel()
        isQuestionSession = true
        activeQuestion = question
        sourceApplicationName = nil
        lastError = nil
        state = .awaitingAnswer
    }

    public func updateSettings(_ settings: Settings) {
        self.settings = settings
        selectedProfileID = nil
    }

    public func selectProfile(_ id: String) {
        guard canSelectProfile, profileIDs.contains(id) else { return }
        if state.active {
            guard sessionProfileID != id else { return }
            sessionProfileID = id
            refreshContext()
            // Manual selections during recording apply to this dictation only.
        } else {
            selectedProfileID = id
        }
    }

    public func toggle(captureSelection: Bool = false) {
        switch state {
        case .recording:
            if canSubmitRecording { stop() }
            else { cancel() }
        case .loadingModel, .preparing:
            cancel()
        default:
            if !state.active { start(captureSelection: captureSelection) }
        }
    }

    public func start() {
        start(captureSelection: false)
    }

    private func start(captureSelection: Bool) {
        guard !state.active, let settings else { return }
        // The hotkey handler's first action: snapshot focus before any
        // widget, microphone permission prompt, or model loading.
        sessionSelectedText = activeQuestion == nil ? output.captureTarget(includeSelection: captureSelection) : nil
        let application = activeQuestion == nil ? applicationName() : nil
        sourceApplicationName = application
        isQuestionSession = activeQuestion != nil
        sessionSettings = settings
        sessionContext = nil
        contextMessageCount = nil
        interactiveTranscript = nil
        advanceToInstruction = false
        isRecordingInstruction = false
        isMicrophonePaused = false
        sessionProfileID = activeQuestion == nil
            ? (selectedProfileID ?? settings.profile(forApplication: application) ?? settings.defaultProfileID)
            : Settings.normalProfile
        answerSubmitted = false
        // An idle menu choice is an explicit override for the next recording only.
        selectedProfileID = nil
        task?.cancel()
        meterTask?.cancel()
        let id = UUID()
        sessionID = id
        elapsed = 0
        levels = Array(repeating: 0, count: 23)
        partialTranscript = ""
        lastError = nil
        state = .loadingModel
        // Preview the actual bounded context for this prompt from the original
        // focused editor. The widget shows only the number of messages.
        refreshContext()
        record(settings: settings, id: id, instruction: false)
    }

    /// Continue from the first segment into the instruction. Do not
    /// recapture the source application or the original paste target.
    private func startPromptRecording() {
        guard state == .transcribing,
              interactiveTranscript != nil,
              let settings = sessionSettings else { return }
        elapsed = 0
        levels = Array(repeating: 0, count: 23)
        partialTranscript = ""
        isMicrophonePaused = false
        state = .preparing
        record(settings: settings, id: sessionID, instruction: true)
    }

    private func record(settings: Settings, id: UUID, instruction: Bool) {
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try Task.checkCancellation()
                try await transcriber.prepare()
                guard !Task.isCancelled, sessionID == id else { return }
                state = .preparing
                let chunks = try await recorder.start(inputDevice: settings.config.recording.input_device)
                guard !Task.isCancelled, sessionID == id else { return }
                state = .recording
                startMeter(id: id, maxDuration: settings.config.recording.max_duration_seconds)
                let transcript = try await transcriber.transcribe(chunks) { [weak self] text in
                    guard let self, self.sessionID == id, (self.state == .recording || self.state == .transcribing) else { return }
                    self.partialTranscript = text
                }
                guard !Task.isCancelled, sessionID == id else { return }
                let signal = recorder.hasSignal
                recorder.cancel()
                guard signal, !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    lastError = "No audible speech in the recording"
                    if instruction, let original = interactiveTranscript {
                        copyRaw(original, id: id)
                    } else {
                        finish(.error("No speech detected"), id: id)
                    }
                    return
                }

                // Agent answers are verbatim and isolated from ordinary output:
                // no paste target, clipboard, app context or model cleanup.
                if let question = activeQuestion {
                    guard answerSubmitted else {
                        finish(.error("Answer not submitted"), id: id)
                        return
                    }
                    do {
                        guard let questionQueue else { throw ConfigurationError("Question queue unavailable") }
                        try questionQueue.answer(question, text: transcript)
                        activeQuestion = nil
                        finish(.ready(.answered), id: id)
                    } catch {
                        lastError = error.localizedDescription
                        finish(.error("Answer not saved"), id: id)
                    }
                    return
                }

                if !instruction && advanceToInstruction {
                    interactiveTranscript = transcript
                    advanceToInstruction = false
                    isRecordingInstruction = true
                    partialTranscript = ""
                    // Explicit add-instruction action: retain the selected
                    // profile, original text, context and original paste target.
                    startPromptRecording()
                    return
                }

                // The first recording is always the model input, never the
                // second recording. The latter is the actual cleanup prompt.
                let text: String
                let prompt: String?
                if instruction {
                    guard let original = interactiveTranscript else {
                        finish(.error("Original text unavailable"), id: id)
                        return
                    }
                    text = original
                    if let base = currentProfilePrompt {
                        prompt = base + "\n\nAdditional spoken instruction (takes precedence over the profile's formatting directions if they conflict):\n" + transcript + "\n\nApply the instruction to the supplied text. Return only the result."
                    } else {
                        prompt = transcript + "\n\nApply this instruction to the supplied text. Return only the result."
                    }
                } else {
                    text = transcript
                    prompt = currentProfilePrompt
                }

                let finalText: String
                if let prompt {
                    state = .cleaning
                    do {
                        let reference = sessionProfileID.flatMap { self.sessionSettings?.reference(for: $0) }
                        let cleaned = try await cleaner.clean(text, prompt: prompt, context: sessionContext,
                                                              reference: reference, selectedText: sessionSelectedText,
                                                              configuration: settings.config.cleanup)
                        guard !Task.isCancelled, sessionID == id else { return }
                        guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            throw ConfigurationError("Cleanup returned empty text")
                        }
                        finalText = cleaned
                    } catch {
                        guard !Task.isCancelled, sessionID == id else { return }
                        lastError = error.localizedDescription
                        copyRaw(text, id: id)
                        return
                    }
                } else {
                    // No cleanup bypasses Ollama.
                    finalText = text
                }
                lastResult = finalText
                do {
                    let outcome = try await output.deliver(finalText)
                    guard !Task.isCancelled, sessionID == id else { return }
                    finish(.ready(outcome), id: id)
                } catch {
                    guard !Task.isCancelled, sessionID == id else { return }
                    lastError = error.localizedDescription
                    finish(.error("Clipboard unavailable"), id: id)
                }
            } catch {
                guard !Task.isCancelled, sessionID == id else { return }
                let signal = recorder.hasSignal
                recorder.cancel()
                lastError = error.localizedDescription
                if activeQuestion != nil {
                    // A partial answer is never published or copied automatically.
                    finish(.error("Answer recording failed"), id: id)
                    return
                }
                if instruction, let original = interactiveTranscript {
                    // Never paste or copy a partial cleanup instruction.
                    copyRaw(original, id: id)
                    return
                }
                // If streaming fails after producing some text, recover it
                // on the clipboard only; never paste an incomplete result.
                let recovered = partialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                if signal && !recovered.isEmpty {
                    lastResult = recovered
                    do {
                        try output.copy(recovered)
                        finish(.ready(.copiedPartial), id: id)
                    } catch {
                        lastError = error.localizedDescription
                        finish(.error("Clipboard unavailable"), id: id)
                    }
                    return
                }
                let title: String
                switch state {
                case .loadingModel: title = "Model loading failed"
                case .preparing: title = "Microphone unavailable"
                default: title = "Transcription failed"
                }
                finish(.error(title), id: id)
            }
        }
    }

    private func copyRaw(_ text: String, id: UUID) {
        lastResult = text
        do {
            try output.copy(text)
            finish(.ready(.copiedRaw), id: id)
        } catch {
            lastError = error.localizedDescription
            finish(.error("Clipboard unavailable"), id: id)
        }
    }

    private func startMeter(id: UUID, maxDuration: Int) {
        let clock = ContinuousClock()
        let start = clock.now
        let previousElapsed = elapsed
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 85_000_000) } catch { return }
                guard let self, self.sessionID == id, self.state == .recording else { return }
                let duration = start.duration(to: clock.now).components
                self.elapsed = previousElapsed + Double(duration.seconds) + Double(duration.attoseconds) / 1e18
                self.levels = self.recorder.meter()
                if self.elapsed >= Double(maxDuration) {
                    if self.activeQuestion != nil {
                        self.task?.cancel()
                        self.recorder.cancel()
                        self.lastError = "Recording limit reached. Try again."
                        self.finish(.error("Recording limit reached"), id: id)
                    } else { self.stop() }
                    return
                }
            }
        }
    }

    /// Pause only the input device, never the transcription task or original
    /// paste target. Previously queued samples may still finish decoding.
    public func toggleMicrophonePause() {
        guard state == .recording, let settings = sessionSettings else { return }
        if isMicrophonePaused {
            do {
                try recorder.resume()
                isMicrophonePaused = false
                lastError = nil
                startMeter(id: sessionID, maxDuration: settings.config.recording.max_duration_seconds)
            } catch {
                lastError = error.localizedDescription
            }
        } else {
            recorder.pause()
            meterTask?.cancel()
            meterTask = nil
            levels = Array(repeating: 0, count: 23)
            isMicrophonePaused = true
        }
    }

    public func stop() {
        if activeQuestion != nil && state == .recording { answerSubmitted = true }
        finishRecording(addInstruction: false)
    }

    /// Request one additional spoken instruction for the selected profile.
    /// No cleanup uses the instruction alone.
    public func addInstruction() {
        guard activeQuestion == nil, state == .recording, !isRecordingInstruction else { return }
        finishRecording(addInstruction: true)
    }

    private func finishRecording(addInstruction: Bool) {
        guard state == .recording else { return }
        advanceToInstruction = addInstruction && !isRecordingInstruction
        meterTask?.cancel()
        meterTask = nil
        state = .transcribing
        // Close the input; the existing recognition task drains its queue and
        // flushes the final audio chunk before publishing the full transcript.
        recorder.stop()
        isMicrophonePaused = false
        // Refresh before awaiting final recognition or model cleanup. This
        // also revalidates the original editor, so a changed target cannot
        // result in stale or unrelated context being sent to the model.
        refreshContext()
    }

    private func refreshContext() {
        sessionContext = nil
        guard activeQuestion == nil else { contextMessageCount = nil; return }
        if let id = sessionProfileID, let policy = sessionSettings?.promptDefinition(for: id)?.context {
            sessionContext = contextProvider.capture(policy: policy, application: sourceApplicationName)
        }
        let count = sessionContext?.messages.count ?? 0
        contextMessageCount = count > 0 ? count : nil
    }

    private func finish(_ finalState: SessionState, id: UUID) {
        guard sessionID == id else { return }
        meterTask?.cancel()
        meterTask = nil
        output.cancel()
        partialTranscript = ""
        sessionSettings = nil
        sessionContext = nil
        sessionSelectedText = nil
        sessionProfileID = nil
        interactiveTranscript = nil
        advanceToInstruction = false
        isRecordingInstruction = false
        isMicrophonePaused = false
        state = finalState
        let duration: UInt64
        if case .ready = finalState { duration = 2_200_000_000 } else { duration = 5_000_000_000 }
        task = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: duration) } catch { return }
            guard let self, self.sessionID == id else { return }
            self.contextMessageCount = nil
            self.state = self.activeQuestion == nil ? .idle : .awaitingAnswer
            if self.activeQuestion == nil { self.isQuestionSession = false }
        }
    }

    public func cancel() {
        sessionID = UUID()
        task?.cancel()
        task = nil
        meterTask?.cancel()
        meterTask = nil
        recorder.cancel()
        output.cancel()
        partialTranscript = ""
        sessionSettings = nil
        sessionContext = nil
        sessionSelectedText = nil
        sessionProfileID = nil
        contextMessageCount = nil
        interactiveTranscript = nil
        advanceToInstruction = false
        isRecordingInstruction = false
        isMicrophonePaused = false
        activeQuestion = nil
        answerSubmitted = false
        state = .idle
        isQuestionSession = false
    }
}
