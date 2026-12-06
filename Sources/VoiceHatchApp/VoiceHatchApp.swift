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
    private lazy var safeOutput = SafeTranscriptOutput(environment: outputEnvironment)
    private lazy var controller = SessionController(
        transcriber: FluidTranscriber(),
        recorder: MicrophoneRecorder(),
        output: safeOutput,
        contextProvider: SlackThreadContextProvider(output: safeOutput, environment: outputEnvironment),
        applicationName: { [presentation = sourcePresentation] in presentation.captureName() }
    )
    private let store = ConfigurationStore()
    private var widget: RecordingWidget?
    private var statusItem: NSStatusItem?
    private var menu = NSMenu()
    private var hotKey: HotKey?
    private var observation: AnyCancellable?
    private var shortcut: Shortcut?
    private var configError: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        #if DEBUG
        outputEnvironment.logPermissionStatus()
        #endif
        widget = RecordingWidget(controller: controller, sourcePresentation: sourcePresentation)
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        item.menu = menu
        menu.delegate = self
        do {
            hotKey = try HotKey()
            hotKey?.onPress = { [weak self] in self?.controller.toggle() }
        } catch { configError = error.localizedDescription }
        reload()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(reloadFromCLI(_:)), name: ConfigurationReload.request,
            object: nil, suspensionBehavior: .deliverImmediately
        )
        observation = controller.$state.sink { [weak self] state in
            guard let self else { return }
            self.updateStatusIcon(state)
            self.widget?.update(state: state)
        }
        rebuildMenu()
    }

    func menuWillOpen(_ menu: NSMenu) { rebuildMenu() }

    private func updateStatusIcon(_ state: SessionState) {
        let symbol: String
        let description: String
        switch state {
        case .idle: symbol = configError == nil ? "waveform" : "exclamationmark.circle"; description = "VoiceHatch — ready"
        case .preparing: symbol = "mic"; description = "VoiceHatch — starting microphone"
        case .recording: symbol = "mic.fill"; description = "VoiceHatch — live transcription"
        case .loadingModel: symbol = "arrow.down.circle"; description = "VoiceHatch — preparing local speech model"
        case .transcribing: symbol = "waveform.circle.fill"; description = "VoiceHatch — processing"
        case .cleaning: symbol = "sparkles"; description = "VoiceHatch — cleaning"
        case .ready(let result):
            symbol = "checkmark.circle"
            description = result == .pasted ? "VoiceHatch — pasted" : "VoiceHatch — copied"
        case .error: symbol = "exclamationmark.circle"; description = "VoiceHatch — error"
        }
        let image = state == .idle && configError == nil
            ? MenuBarIcon.idle(accessibilityDescription: description)
            : NSImage(systemSymbolName: symbol, accessibilityDescription: description)
        image?.isTemplate = true
        statusItem?.button?.image = image
        statusItem?.button?.toolTip = description
        statusItem?.button?.setAccessibilityLabel(description)
    }

    private func rebuildMenu() {
        menu.removeAllItems()
        menu.autoenablesItems = false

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
            let label = controller.state == .recording
                ? (controller.isRecordingInstruction ? "Submit Instruction" : "Submit Dictation")
                : "Start Dictation"
            let title = shortcut.map { "\(label)    \($0.display)" } ?? label
            add(title, action: #selector(toggle), enabled: controller.settings != nil)
        }
        if controller.state.active {
            add("Cancel", action: #selector(cancel))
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
                hotKey?.onPress = { [weak self] in self?.controller.toggle() }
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
        controller.cancel()
    }
}
