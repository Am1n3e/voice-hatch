import AppKit
import Combine
import SwiftUI
import VoiceHatchCore

private class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private class WidgetHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private enum WidgetLayout {
    static let width: CGFloat = 424
    static let barHeight: CGFloat = 38
    static let actionWidth: CGFloat = 25
    static let gap: CGFloat = 5
    static let profileNameWidth: CGFloat = 68
    static let appNameWidth: CGFloat = 60
    static let menuRowHeight: CGFloat = 34
    static let menuHeaderHeight: CGFloat = 19
    static let menuPadding: CGFloat = 4
    static let maxMenuRows = 7

    static func menuRowsHeight(_ count: Int) -> CGFloat {
        menuRowHeight * CGFloat(min(count, maxMenuRows))
    }

    static func menuHeight(_ count: Int) -> CGFloat {
        menuHeaderHeight + menuRowsHeight(count) + menuPadding * 2
    }

    static func questionHeight(_ question: QueuedQuestion) -> CGFloat {
        question.context.isEmpty && question.question.count < 150 ? 108 : 240
    }

    static func height(menuOpen: Bool, count: Int, question: QueuedQuestion? = nil) -> CGFloat {
        if let question { return barHeight + gap + questionHeight(question) }
        return barHeight + (menuOpen ? gap + menuHeight(count) : 0)
    }
}

private struct WidgetTooltip {
    let title: String
    let detail: String
}

/// The menu is local to the nonactivating widget, not an AppKit menu that
/// would take focus away from the editor selected before dictation.
@MainActor
private final class WidgetPresentation: ObservableObject {
    @Published var menuOpen = false
    @Published private(set) var tooltip: WidgetTooltip?
    private var hoverTask: Task<Void, Never>?
    private var hoverID: String?

    func hover(_ inside: Bool, id: String, title: String, detail: String) {
        if !inside {
            if hoverID == id { clearTooltip() }
            return
        }
        clearTooltip()
        guard !menuOpen else { return }
        hoverID = id
        hoverTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
            guard let self, !Task.isCancelled, self.hoverID == id, !self.menuOpen else { return }
            self.tooltip = WidgetTooltip(title: title, detail: detail)
        }
    }

    func clearTooltip() {
        hoverTask?.cancel()
        hoverTask = nil
        hoverID = nil
        tooltip = nil
    }
}

@MainActor
final class RecordingWidget {
    private let panel: NSPanel
    private let controller: SessionController
    private let presentation = WidgetPresentation()
    private var menuObservation: AnyCancellable?
    private var tooltipObservation: AnyCancellable?
    private var tooltipPanel: NSPanel?
    private var outsideClickMonitor: Any?
    private var currentState: SessionState = .idle

    init(controller: SessionController, sourcePresentation: SourceApplicationPresentation) {
        self.controller = controller
        panel = NonActivatingPanel(contentRect: NSRect(x: 0, y: 0, width: WidgetLayout.width, height: WidgetLayout.barHeight),
                                   styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = WidgetHost(rootView: WidgetView(controller: controller,
                                                            sourcePresentation: sourcePresentation,
                                                            presentation: presentation))
        panel.setContentSize(NSSize(width: WidgetLayout.width, height: WidgetLayout.barHeight))

        menuObservation = presentation.$menuOpen.removeDuplicates().sink { [weak self] open in
            guard let self else { return }
            self.presentation.clearTooltip()
            self.layout(menuOpen: open)
            self.updateOutsideClickMonitor(open: open)
        }
        tooltipObservation = presentation.$tooltip.sink { [weak self] tooltip in
            self?.updateTooltip(tooltip)
        }
    }

    func update(state: SessionState) {
        currentState = state
        presentation.clearTooltip()
        // Never leave the expanded selector visible in a processing/result state.
        if state != .recording && presentation.menuOpen {
            presentation.menuOpen = false
        }
        layout(menuOpen: presentation.menuOpen)
    }

    /// A menu selection is an explicit request to reveal the question. Make
    /// the already laid-out panel frontmost after the menu has been dismissed.
    func presentQuestion() {
        guard controller.state == .awaitingAnswer, controller.activeQuestion != nil else { return }
        update(state: .awaitingAnswer)
        panel.orderFrontRegardless()
    }

    private func layout(menuOpen: Bool) {
        guard currentState != .idle else {
            panel.orderOut(nil)
            return
        }
        let open = menuOpen && currentState == .recording
        let desiredHeight = WidgetLayout.height(menuOpen: open, count: controller.profileOptions.count,
                                                question: controller.activeQuestion)
        if !panel.isVisible || panel.frame.height != desiredHeight {
            let location = NSEvent.mouseLocation
            let screen = (panel.isVisible ? panel.screen : nil)
                ?? NSScreen.screens.first { $0.frame.contains(location) } ?? NSScreen.main
            if let visible = screen?.visibleFrame {
                // Identical top edge for the compact bar and the expanded menu.
                panel.setFrame(NSRect(x: visible.midX - WidgetLayout.width / 2,
                                      y: visible.maxY - desiredHeight - 16,
                                      width: WidgetLayout.width, height: desiredHeight), display: true)
            }
            if !panel.isVisible { panel.orderFrontRegardless() }
        }
    }

    /// A separate, mouse-transparent panel leaves the recording widget's
    /// size, click targets and the original editor's focus unchanged.
    private func updateTooltip(_ tooltip: WidgetTooltip?) {
        guard let tooltip, panel.isVisible, currentState != .idle,
              !presentation.menuOpen else {
            tooltipPanel?.orderOut(nil)
            return
        }
        let tip: NSPanel
        if let existing = tooltipPanel {
            tip = existing
        } else {
            tip = NonActivatingPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
            tip.isOpaque = false
            tip.backgroundColor = .clear
            tip.hasShadow = true
            tip.ignoresMouseEvents = true
            tip.hidesOnDeactivate = false
            tip.isReleasedWhenClosed = false
            tip.level = NSWindow.Level(rawValue: panel.level.rawValue + 1)
            tip.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            tooltipPanel = tip
        }
        let host = NSHostingView(rootView: WidgetTooltipView(tooltip: tooltip))
        tip.contentView = host
        let size = host.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        let visible = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? panel.frame
        let x = min(max(NSEvent.mouseLocation.x - size.width / 2, visible.minX + 4),
                    max(visible.minX + 4, visible.maxX - size.width - 4))
        tip.setFrame(NSRect(x: x, y: panel.frame.minY - size.height - 5,
                            width: size.width, height: size.height), display: true)
        tip.orderFrontRegardless()
    }

    private func updateOutsideClickMonitor(open: Bool) {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
        guard open else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.presentation.menuOpen else { return }
                if !self.panel.frame.contains(NSEvent.mouseLocation) {
                    self.presentation.menuOpen = false
                }
            }
        }
    }
}

private struct WidgetTooltipView: View {
    let tooltip: WidgetTooltip

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(tooltip.title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
            Text(tooltip.detail)
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.68))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .fixedSize(horizontal: true, vertical: true)
        .background {
            RoundedRectangle(cornerRadius: 7)
                .fill(Color(red: 0.137, green: 0.149, blue: 0.172))
                .overlay {
                    RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.14), lineWidth: 1)
                }
        }
        .preferredColorScheme(.dark)
        .accessibilityHidden(true)
    }
}

private struct WidgetView: View {
    @ObservedObject var controller: SessionController
    let sourcePresentation: SourceApplicationPresentation
    @ObservedObject var presentation: WidgetPresentation

    private let accent = Color(red: 0.99, green: 0.36, blue: 0.38)
    private let mint = Color(red: 0.46, green: 0.92, blue: 0.75)
    private let barColor = Color(red: 0.095, green: 0.11, blue: 0.13)
    private let menuColor = Color(red: 0.137, green: 0.149, blue: 0.172)

    private var menuVisible: Bool {
        controller.activeQuestion == nil && presentation.menuOpen && controller.state == .recording && !controller.isRecordingInstruction
    }

    var body: some View {
        VStack(spacing: WidgetLayout.gap) {
            if controller.state != .idle {
                bar
                if let question = controller.activeQuestion { questionPanel(question) }
                else if menuVisible { profileMenu }
            }
        }
        .frame(width: WidgetLayout.width,
               height: WidgetLayout.height(menuOpen: menuVisible, count: controller.profileOptions.count,
                                           question: controller.activeQuestion),
               alignment: .top)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
    }

    private var bar: some View {
        HStack(spacing: 6) {
            if controller.isQuestionSession || controller.state == .ready(.answered) {
                HStack(spacing: 4) {
                    Image(systemName: "questionmark.bubble").font(.system(size: 11, weight: .medium))
                    Text("Question").font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(.white.opacity(0.93))
                .fixedSize()
            } else if controller.state == .recording && !controller.isRecordingInstruction {
                profilePicker
            } else {
                sourceApp
                    .help(sourceDescription)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Source application")
                    .accessibilityValue(sourceDescription)
            }
            Rectangle().fill(.white.opacity(0.15)).frame(width: 1, height: 15)
            if controller.state == .recording {
                liveTranscript
                if controller.isRecordingInstruction {
                    Text("Prompt")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(mint)
                        .fixedSize()
                        .accessibilityLabel("Recording cleanup instruction")
                }
                submissionControls
            } else if controller.state == .awaitingAnswer, let question = controller.activeQuestion {
                Text(question.question)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                recordAnswerButton
            } else {
                status.frame(maxWidth: .infinity, alignment: .leading)
                if case .error = controller.state, controller.activeQuestion != nil { recordAnswerButton }
            }
            iconButton("xmark", label: controller.state.active ? "Cancel" : "Dismiss",
                       foreground: .white.opacity(0.6)) { controller.cancel() }
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .frame(width: WidgetLayout.width, height: WidgetLayout.barHeight)
        .background {
            RoundedRectangle(cornerRadius: WidgetLayout.barHeight / 2)
                .fill(barColor.opacity(0.97))
                .overlay {
                    RoundedRectangle(cornerRadius: WidgetLayout.barHeight / 2)
                        .strokeBorder(.white.opacity(0.16), lineWidth: 1)
                }
        }
    }

    private var recordAnswerButton: some View {
        submissionButton("mic.fill", label: "Record answer", detail: "Start recording your answer") {
            controller.start()
        }
        .background(mint.opacity(0.13), in: RoundedRectangle(cornerRadius: 6))
        .disabled(controller.settings == nil)
    }

    private func questionPanel(_ question: QueuedQuestion) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Text("Agent question")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.48))
                Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
            }
            .padding(.horizontal, 8)
            .frame(height: WidgetLayout.menuHeaderHeight)
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    Text(verbatim: question.question)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.96))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if case .error = controller.state, let message = controller.lastError {
                        Text(message)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(accent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !question.context.isEmpty {
                        Text("Context")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.5))
                        // Preserve the supplied Markdown exactly. No remote
                        // images, links, or embedded content are executed.
                        Text(verbatim: question.context)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.77))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
            }
            Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
            HStack(spacing: 5) {
                Image(systemName: "doc.text").font(.system(size: 10))
                Text(question.answerURL.path)
                    .font(.system(size: 9.5, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white.opacity(0.5))
            .padding(.horizontal, 8)
            .frame(height: 21)
            .help("Answer will be saved to \(question.answerURL.path)")
        }
        .padding(WidgetLayout.menuPadding)
        .frame(width: WidgetLayout.width, height: WidgetLayout.questionHeight(question), alignment: .top)
        .background {
            RoundedRectangle(cornerRadius: 8).fill(menuColor)
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.13), lineWidth: 1) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Question and context")
    }

    // Measure only the app/profile labels so their frames remain compact.
    // Their fixed maximums leave the caption to take the actual leftover width.
    private func labelWidth(_ text: String, font: NSFont, cap: CGFloat) -> CGFloat {
        min(cap, ceil((text as NSString).size(withAttributes: [.font: font]).width) + 1)
    }

    private var sourceApp: some View {
        let name = controller.sourceApplicationName ?? "Unknown app"
        return HStack(spacing: 4) {
            Group {
                if let icon = sourcePresentation.icon {
                    Image(nsImage: icon).resizable().scaledToFit()
                } else {
                    Image(systemName: "app").resizable().scaledToFit()
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .frame(width: 14, height: 14)
            Text(name)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.94))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: labelWidth(name, font: .systemFont(ofSize: 11, weight: .semibold),
                                         cap: WidgetLayout.appNameWidth), alignment: .leading)
            if let count = controller.contextMessageCount {
                contextBadge(count)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var sourceDescription: String {
        let name = controller.sourceApplicationName ?? "Unknown app"
        guard let count = controller.contextMessageCount else { return name }
        return "\(name), \(count) context \(count == 1 ? "message" : "messages")"
    }

    private func contextBadge(_ count: Int) -> some View {
        HStack(spacing: 2) {
            Image(systemName: "text.bubble").font(.system(size: 9, weight: .semibold))
            Text(String(count)).font(.system(size: 9, weight: .semibold).monospacedDigit())
        }
        .foregroundStyle(mint)
        .accessibilityHidden(true)
    }

    private var profilePicker: some View {
        let name = controller.currentProfileID.map(Settings.profileLabel) ?? "Profiles"
        let noCleanup = controller.currentProfileID == Settings.normalProfile
        return Button {
            presentation.menuOpen.toggle()
        } label: {
            HStack(spacing: 4) {
                sourceApp
                Text("·").font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.35))
                Text(name)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(noCleanup ? .white.opacity(0.65) : mint)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: labelWidth(name, font: .systemFont(ofSize: 10.5, weight: .semibold),
                                             cap: WidgetLayout.profileNameWidth), alignment: .leading)
                Image(systemName: menuVisible ? "chevron.up" : "chevron.down")
                    .font(.system(size: 7, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
            }
            .padding(.horizontal, 2)
            .frame(height: 25)
            .background(presentation.menuOpen ? .white.opacity(0.07) : .clear,
                        in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(!controller.canSelectProfile)
        .onHover { inside in
            presentation.hover(inside, id: "profiles", title: "Profiles", detail: "\(sourceDescription) · \(name)")
        }
        .accessibilityLabel("Profiles")
        .accessibilityValue("\(sourceDescription), selected \(name)")
        .accessibilityHint(menuVisible ? "Close profiles" : "Show profiles")
    }

    private var liveTranscript: some View {
        HStack(spacing: 5) {
            pauseControl
            if controller.isMicrophonePaused {
                Text("Paused")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.orange.opacity(0.9))
                    .fixedSize()
                    .accessibilityLabel("Microphone paused")
            } else {
                HStack(spacing: 2) {
                    Circle().fill(accent).frame(width: 4, height: 4)
                        .accessibilityLabel("Recording active")
                    waveform
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            GeometryReader { geometry in
                let font = NSFont.systemFont(ofSize: 11, weight: .medium)
                let words = TranscriptTail.fit(controller.partialTranscript, maxWidth: max(0, Double(geometry.size.width - 1))) { text in
                    Double((text as NSString).size(withAttributes: [.font: font]).width)
                }
                Text(words)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
                    .accessibilityLabel("Recent transcript")
                    .accessibilityValue(words)
            }
            .frame(height: 16)
        }
        .frame(maxWidth: .infinity)
    }

    private var waveform: some View {
        HStack(spacing: 1.5) {
            ForEach(Array(controller.levels.suffix(6).enumerated()), id: \.offset) { _, level in
                Capsule().fill(accent.opacity(0.4 + level * 0.6))
                    .frame(width: 1.6, height: max(2, 12 * level))
            }
        }
        .frame(height: 14)
        .animation(.linear(duration: 0.085), value: controller.levels)
        .accessibilityLabel("Microphone level")
    }

    private var profileMenu: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Text("Profiles")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.48))
                Rectangle().fill(.white.opacity(0.10)).frame(height: 1)
            }
            .padding(.horizontal, 6)
            .frame(height: WidgetLayout.menuHeaderHeight)

            if controller.profileOptions.count > WidgetLayout.maxMenuRows {
                ScrollView {
                    menuRows
                }
                .frame(height: WidgetLayout.menuRowsHeight(controller.profileOptions.count))
            } else {
                menuRows
            }
        }
        .padding(WidgetLayout.menuPadding)
        .frame(width: WidgetLayout.width,
               height: WidgetLayout.menuHeight(controller.profileOptions.count), alignment: .top)
        .background {
            RoundedRectangle(cornerRadius: 8).fill(menuColor)
                .overlay {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.13), lineWidth: 1)
                }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Profiles menu")
    }

    private var menuRows: some View {
        VStack(spacing: 0) {
            ForEach(controller.profileOptions) { option in
                ProfileMenuRow(option: option, selected: controller.currentProfileID == option.id, tint: mint) {
                    presentation.menuOpen = false
                    controller.selectProfile(option.id)
                }
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch controller.state {
        case .preparing:
            progress(title: controller.isRecordingInstruction ? "Starting prompt…" : "Starting…", icon: "mic")
        case .loadingModel:
            progress(title: "Loading model…", icon: "arrow.down.circle")
        case .transcribing:
            progress(title: "Finalizing…", icon: "waveform")
        case .cleaning:
            progress(title: "Cleaning…", icon: "sparkles")
        case .ready(let outcome):
            switch outcome {
            case .answered:
                feedback(title: "Answered", icon: "checkmark", tint: mint)
            case .pasted:
                feedback(title: "Pasted", icon: "checkmark", tint: mint)
            case .copiedPartial:
                feedback(title: "Partial copied", icon: "checkmark", tint: mint)
            case .copiedRaw:
                feedback(title: "Raw copied", icon: "checkmark", tint: mint)
                    .help("Raw copied — cleanup failed")
                    .accessibilityLabel("Raw copied — cleanup failed")
            default:
                feedback(title: "Copied", icon: "checkmark", tint: mint)
            }
        case let .error(message):
            feedback(title: message, icon: "exclamationmark", tint: accent)
        case .idle, .awaitingAnswer, .recording:
            EmptyView()
        }
    }

    private func progress(title: String, icon: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color(red: 0.64, green: 0.73, blue: 1))
                .frame(width: 14)
            Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
            Spacer(minLength: 2)
            ProgressView().controlSize(.mini).tint(.white)
        }
        .help(title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }

    private func feedback(title: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint).frame(width: 14)
            Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
            Spacer(minLength: 0)
        }
        .help(title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }

    private var pauseControl: some View {
        let paused = controller.isMicrophonePaused
        return Button {
            presentation.clearTooltip()
            controller.toggleMicrophonePause()
        } label: {
            Image(systemName: paused ? "mic.slash.fill" : "mic.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(paused ? .orange : .white.opacity(0.65))
                .frame(width: 23, height: 23)
                .background(paused ? .orange.opacity(0.13) : .white.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { inside in
            presentation.hover(inside, id: "microphone",
                               title: paused ? "Resume microphone" : "Pause microphone",
                               detail: paused ? (controller.lastError ?? "Continue this recording") : "Stop capture without losing your text")
        }
        .accessibilityLabel(paused ? "Resume microphone" : "Pause microphone")
        .accessibilityHint(paused ? "Continue this recording" : "Stop capture without losing your text")
    }

    private var submissionControls: some View {
        HStack(spacing: 0) {
            submissionButton("arrow.up", label: controller.activeQuestion == nil ? "Submit" : "Submit answer", detail: controller.activeQuestion != nil ? "Write your answer to its Markdown file" : (controller.isRecordingInstruction ? "Apply your instruction and deliver the text" : "Deliver text using the selected profile")) {
                controller.stop()
            }
            if controller.activeQuestion == nil && !controller.isRecordingInstruction {
                Rectangle().fill(mint.opacity(0.25)).frame(width: 1, height: 13)
                submissionButton("plus.bubble", label: "Submit, then prompt", detail: "Finalize your dictation and record a spoken instruction") {
                    controller.addInstruction()
                }
            }
        }
        .background(mint.opacity(0.13), in: RoundedRectangle(cornerRadius: 6))
        .disabled(!controller.canSubmitRecording)
        .opacity(controller.canSubmitRecording ? 1 : 0.35)
        .fixedSize()
    }

    private func submissionButton(_ symbol: String, label: String, detail: String, action: @escaping () -> Void) -> some View {
        Button {
            presentation.clearTooltip()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: symbol == "plus.bubble" ? 13 : 11, weight: .semibold))
                .foregroundStyle(mint)
                .frame(width: WidgetLayout.actionWidth, height: 23)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            presentation.hover(inside, id: symbol, title: label, detail: detail)
        }
        .accessibilityLabel(label)
        .accessibilityHint(detail)
    }

    private func iconButton(_ symbol: String, label: String, foreground: Color = .white, action: @escaping () -> Void) -> some View {
        Button {
            presentation.clearTooltip()
            action()
        } label: {
            Image(systemName: symbol).font(.system(size: 9, weight: .semibold))
                .foregroundStyle(foreground).frame(width: 18, height: 23)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            presentation.hover(inside, id: symbol, title: label,
                               detail: controller.state.active ? "Discard the current recording" : "Close the widget")
        }
        .accessibilityLabel(label)
        .accessibilityHint(controller.state.active ? "Discard the current recording" : "Close the widget")
    }
}

private struct ProfileMenuRow: View {
    let option: ProfileOption
    let selected: Bool
    let tint: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 8) {
                        Text(option.name)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(selected ? tint : .white.opacity(0.92))
                            .lineLimit(1)
                            .layoutPriority(1)
                        Spacer(minLength: 0)
                        Text(option.relativePath ?? "Built-in")
                            .font(option.relativePath == nil ? .system(size: 9.5) : .system(size: 9, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.45))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    HStack(spacing: 8) {
                        Text(option.description)
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.58))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Text(option.applicationLabel ?? "All apps")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(option.applicationLabel == nil ? .white.opacity(0.38) : tint.opacity(0.75))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 156, alignment: .trailing)
                            .layoutPriority(1)
                    }
                }
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint)
                    .opacity(selected ? 1 : 0)
                    .frame(width: 13)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 6)
            .frame(height: WidgetLayout.menuRowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 4)
                    .fill(hovering ? .white.opacity(0.09) : selected ? tint.opacity(0.045) : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("\(option.name) — \(option.description) · \(option.relativePath ?? "Built-in") · \(option.applicationLabel ?? "All apps")")
        .accessibilityLabel(option.name)
        .accessibilityHint("\(option.description) · \(option.relativePath ?? "Built-in") · \(option.applicationLabel ?? "All apps")")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
