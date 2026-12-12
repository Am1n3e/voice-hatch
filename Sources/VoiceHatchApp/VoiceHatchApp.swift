import AppKit
import Combine
import VoiceHatchCore

@main
enum VoiceHatchApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        // AppKit owns the menu bar lifecycle; SwiftUI renders only the widget.
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let outputEnvironment = MacTextOutput()
    private let sourcePresentation = SourceApplicationPresentation()
    private let questionQueue = QuestionQueue()
    private var pendingQuestions: [QueuedQuestion] = []
    private lazy var safeOutput = SafeTranscriptOutput(environment: outputEnvironment)
    private lazy var controller = SessionController(
        transcriber: FluidTranscriber(),
        recorder: MicrophoneRecorder(),
        output: safeOutput,
        contextProvider: SlackThreadContextProvider(output: safeOutput, environment: outputEnvironment),
        questionQueue: questionQueue,
        applicationName: { [presentation = sourcePresentation] in presentation.captureName() }
    )
    private let store = ConfigurationStore()
    private var widget: RecordingWidget?
    private var statusItem: NSStatusItem?
    private let recordingDot = RecordingDot()
    private var recordingDotX: NSLayoutConstraint?
    private var menu = NSMenu()
    private var hotKey: HotKey?
    private var observation: AnyCancellable?
    private var pauseObservation: AnyCancellable?
    private var appActivationObservation: NSObjectProtocol?
    private var shortcut: Shortcut?
    private var configError: String?
    private var menuTracking = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        outputEnvironment.recordStartupDiagnostics()
        // Prepare accessibility ahead of the shortcut. Renderer startup is
        // asynchronous, so a delayed lookup could capture a different field.
        appActivationObservation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.outputEnvironment.prepareFrontmostAccessibility() }
        }
        outputEnvironment.prepareFrontmostAccessibility()
        widget = RecordingWidget(controller: controller, sourcePresentation: sourcePresentation)
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        if let button = item.button {
            recordingDot.isHidden = true
            recordingDot.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(recordingDot)
            let x = recordingDot.centerXAnchor.constraint(equalTo: button.centerXAnchor)
            recordingDotX = x
            NSLayoutConstraint.activate([
                x,
                recordingDot.topAnchor.constraint(equalTo: button.topAnchor, constant: 3),
                recordingDot.widthAnchor.constraint(equalToConstant: 4.5),
                recordingDot.heightAnchor.constraint(equalToConstant: 4.5),
            ])
        }
        item.menu = menu
        menu.delegate = self
        do {
            hotKey = try HotKey()
            hotKey?.onPress = { [weak self] in self?.controller.toggle(captureSelection: true) }
        } catch { configError = error.localizedDescription }
        reload()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(reloadFromCLI(_:)), name: ConfigurationReload.request,
            object: nil, suspensionBehavior: .deliverImmediately
        )
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(questionsChanged(_:)), name: QuestionQueue.changed,
            object: nil, suspensionBehavior: .deliverImmediately
        )
        refreshQuestions()
        observation = controller.$state.sink { [weak self] state in
            guard let self else { return }
            if state == .ready(.answered) { self.refreshQuestions() }
            self.updateStatusIcon(state)
            self.widget?.update(state: state)
        }
        pauseObservation = controller.$isMicrophonePaused.removeDuplicates().sink { [weak self] paused in
            guard let self, self.controller.state == .recording else { return }
            self.updateStatusIcon(.recording, microphonePaused: paused)
        }
        rebuildMenu()
    }

    func menuWillOpen(_ menu: NSMenu) {
        // Changing the status-item width or image during NSMenu tracking can
        // dismiss the menu before the selected item's action is delivered.
        menuTracking = true
        refreshQuestions()
        rebuildMenu()
    }

    func menuDidClose(_ menu: NSMenu) {
        menuTracking = false
        updateStatusIcon(controller.state)
    }

    @objc private func questionsChanged(_ notification: Notification) { refreshQuestions() }

    private func refreshQuestions() {
        if let questions = try? questionQueue.pending() { pendingQuestions = questions }
        updateStatusIcon(controller.state)
    }

    private func updateStatusIcon(_ state: SessionState, microphonePaused: Bool? = nil) {
        guard !menuTracking else { return }
        let paused = microphonePaused ?? controller.isMicrophonePaused
        let symbol: String
        let description: String
        switch state {
        case .idle: symbol = configError == nil ? "waveform" : "exclamationmark.circle"; description = "VoiceHatch — ready"
        case .awaitingAnswer: symbol = "questionmark.bubble"; description = "VoiceHatch — question open"
        case .preparing: symbol = "waveform"; description = "VoiceHatch — starting microphone"
        case .recording: symbol = "waveform"; description = paused ? "VoiceHatch — microphone paused" : "VoiceHatch — live transcription"
        case .loadingModel: symbol = "arrow.down.circle"; description = "VoiceHatch — preparing local speech model"
        case .transcribing: symbol = "waveform.circle.fill"; description = "VoiceHatch — processing"
        case .cleaning: symbol = "sparkles"; description = "VoiceHatch — cleaning"
        case .ready(let result):
            symbol = "checkmark.circle"
            description = result == .answered ? "VoiceHatch — answered" : (result == .pasted ? "VoiceHatch — pasted" : "VoiceHatch — copied")
        case .error: symbol = "exclamationmark.circle"; description = "VoiceHatch — error"
        }
        let useLogo = (state == .idle && configError == nil) || state == .preparing || state == .recording
        let image = useLogo
            ? MenuBarIcon.idle(accessibilityDescription: description)
            : NSImage(systemSymbolName: symbol, accessibilityDescription: description)
        image?.isTemplate = true
        let count = pendingQuestions.count
        statusItem?.length = count == 0 ? NSStatusItem.squareLength : NSStatusItem.variableLength
        let status = count == 0 ? description : "\(description), \(count) pending \(count == 1 ? "question" : "questions")"
        statusItem?.button?.title = ""
        statusItem?.button?.imagePosition = .imageOnly
        let statusImage = image.map { MenuBarIcon.withPendingCount($0, count: count, accessibilityDescription: status) }
        statusItem?.button?.image = statusImage
        // The number of pending questions may widen the image. Anchor the
        // dot above the logo itself, independently of the subscript count.
        recordingDotX?.constant = 16.5 - (statusImage?.size.width ?? 18) / 2
        recordingDot.isHidden = state != .recording || paused
        statusItem?.button?.toolTip = status
        statusItem?.button?.setAccessibilityLabel(status)
    }

    private func rebuildMenu() {
        menu.removeAllItems()
        menu.autoenablesItems = false

        if !pendingQuestions.isEmpty {
            add("Pending questions (\(pendingQuestions.count))", enabled: false)
            for question in pendingQuestions {
                let title = question.question.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                let label = title.count > 84 ? String(title.prefix(81)) + "…" : title
                let item = NSMenuItem(title: label, action: #selector(openQuestion(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = question.id.uuidString
                item.isEnabled = !controller.state.active
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }

        // The widget already shows recording status, app and profile. Only
        // surface actionable failures here rather than duplicating that UI.
        if let configError {
            add("Config: " + String(configError.prefix(180)), enabled: false)
            menu.addItem(.separator())
        } else {
            switch controller.state {
            case .error, .ready(.copiedRaw):
                if let error = controller.lastError {
                    add(String(error.prefix(180)), enabled: false)
                    menu.addItem(.separator())
                }
            default:
                break
            }
        }

        if controller.state == .recording || !controller.state.active {
            let label: String
            if controller.activeQuestion != nil { label = controller.state == .recording ? "Submit Answer" : "Record Answer" }
            else { label = controller.state == .recording ? (controller.isRecordingInstruction ? "Submit Instruction" : "Submit Dictation") : "Start Dictation" }
            let title = controller.state == .recording && !controller.canSubmitRecording
                ? label : (shortcut.map { "\(label)    \($0.display)" } ?? label)
            add(title, action: #selector(toggle), enabled: controller.settings != nil && (controller.state != .recording || controller.canSubmitRecording))
        }
        if controller.state.active || controller.activeQuestion != nil {
            let shortcutCancels = controller.state == .preparing || controller.state == .loadingModel || (controller.state == .recording && !controller.canSubmitRecording)
            let label = controller.state.active ? "Cancel" : "Close Question"
            add(shortcutCancels ? (shortcut.map { "\(label)    \($0.display)" } ?? label) : label, action: #selector(cancel))
        }
        if controller.lastResult != nil {
            add("Copy Last Result", action: #selector(copyLast))
        }
        if !outputEnvironment.hasAccessibilityPermission {
            add("Enable Auto-Paste…", action: #selector(enablePaste))
        }
        menu.addItem(.separator())
        add("Open Config", action: #selector(openConfig))
        add("Reload Config", action: #selector(reload))
        menu.addItem(.separator())
        add("Quit", action: #selector(quit))
    }

    private func add(_ title: String, action: Selector? = nil, enabled: Bool = true) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
        menu.addItem(item)
    }

    @objc private func toggle() { controller.toggle() }
    @objc private func openQuestion(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String, let uuid = UUID(uuidString: id),
              !controller.state.active else { return }
        guard pendingQuestions.contains(where: { $0.id == uuid }) else { return }

        // Let the menu finish tracking before ordering a nonactivating panel
        // forward. Opening it inside the menu action can leave it behind the
        // menu's teardown animation or immediately order it out again.
        menu.cancelTracking()
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.controller.state.active else { return }
            self.refreshQuestions()
            guard let question = self.pendingQuestions.first(where: { $0.id == uuid }) else { return }
            self.controller.openQuestion(question)
            self.widget?.presentQuestion()
        }
    }
    @objc private func cancel() { controller.cancel() }
    @objc private func copyLast() {
        guard let result = controller.lastResult else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(result, forType: .string)
    }

    @objc private func enablePaste() { outputEnvironment.requestPermission() }

    @objc private func openConfig() {
        NSWorkspace.shared.open(store.directory)
    }

    @objc private func reload() {
        performReload(bootstrap: true)
    }

    @objc private func reloadFromCLI(_ notification: Notification) {
        guard let requestID = notification.object as? String, UUID(uuidString: requestID) != nil else { return }
        let matchingDirectory = notification.userInfo?[ConfigurationReload.directoryKey] as? String ==
            store.directory.standardizedFileURL.resolvingSymlinksInPath().path
        if matchingDirectory { performReload(bootstrap: false) }
        let error = matchingDirectory ? configError : "The running app uses a different configuration directory."
        var reply: [String: Any] = [ConfigurationReload.successKey: error == nil]
        if let error { reply[ConfigurationReload.errorKey] = error }
        DistributedNotificationCenter.default().postNotificationName(
            ConfigurationReload.reply, object: requestID, userInfo: reply, deliverImmediately: true
        )
    }

    private func performReload(bootstrap: Bool) {
        do {
            let settings = try bootstrap ? store.load() : store.validateExisting()
            let parsed = try Shortcut.parse(settings.config.shortcut)
            if hotKey == nil {
                hotKey = try HotKey()
                hotKey?.onPress = { [weak self] in self?.controller.toggle(captureSelection: true) }
            }
            try hotKey?.register(parsed)
            shortcut = parsed
            controller.updateSettings(settings)
            configError = nil
        } catch {
            configError = error.localizedDescription
        }
        updateStatusIcon(controller.state)
        rebuildMenu()
    }

    @objc private func quit() {
        controller.cancel()
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        DistributedNotificationCenter.default().removeObserver(self)
        if let appActivationObservation {
            NSWorkspace.shared.notificationCenter.removeObserver(appActivationObservation)
        }
        controller.cancel()
    }
}
