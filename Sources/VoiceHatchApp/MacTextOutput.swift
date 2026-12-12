import AppKit
import ApplicationServices
import Carbon.HIToolbox
import VoiceHatchCore

/// Identity and insertion-point metadata only.
struct PasteTarget: Equatable {
    struct Selection: Equatable {
        let location: CFIndex
        let length: CFIndex
    }

    let pid: pid_t
    let element: AXUIElement
    let selection: Selection?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.pid == rhs.pid && CFEqual(lhs.element, rhs.element) && lhs.selection == rhs.selection
    }
}

@MainActor
final class MacTextOutput: TextOutputEnvironment {
    private var clipboardChangeCount: Int?
    private var didPrompt = false

    init() {
        // AX documents the system-wide object's timeout as process-wide.
        _ = AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.20)
    }

    var hasAccessibilityPermission: Bool { AXIsProcessTrusted() }

    func recordStartupDiagnostics() {
        PasteDiagnostics.record(.startup, hasAccessibilityPermission ? .accessibilityGranted : .accessibilityDenied)
    }

    func prepareFrontmostAccessibility() {
        guard hasAccessibilityPermission,
              let app = NSWorkspace.shared.frontmostApplication,
              !app.isTerminated,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let status = AccessibilityFocus.prepareApplication(in: app.processIdentifier)
        PasteDiagnostics.record(.preparation, .applicationRoleRead, axError: status.rawValue)
    }

    func requestPermission() {
        guard !hasAccessibilityPermission else { return }
        didPrompt = true
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    func focusedEditableTarget() -> PasteTarget? {
        captureRecordingTarget(includeSelection: false).target
    }

    func captureRecordingTarget(includeSelection: Bool) -> (target: PasteTarget?, selectedText: String?) {
        var selectedText: String?
        let target = focusedEditableTarget(diagnosticStage: .capture) { app, field, selection in
            if includeSelection {
                selectedText = self.captureSelectedText(in: app, on: field, expectedSelection: selection)
            }
        }
        if target != nil { PasteDiagnostics.record(.capture, .focusedTargetCaptured) }
        return (target, selectedText)
    }

    private func captureSelectedText(in app: NSRunningApplication, on field: AXUIElement,
                                     expectedSelection: PasteTarget.Selection?) -> String? {
        let pid = app.processIdentifier
        let range = expectedSelection.map { CFRange(location: $0.location, length: $0.length) }
        return AccessibilitySelection.capture(on: field, expectedRange: range, isStillFocused: {
            guard case .success(let current) = AccessibilityFocus.focusedElement(in: pid),
                  CFEqual(current, field) else { return false }
            return !app.isTerminated && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }, isSecureInput: IsSecureEventInputEnabled)
    }

    func focusedEditableTarget(diagnosticStage stage: PasteDiagnostics.Stage?, expectedPID: pid_t? = nil,
                               onCapture: ((NSRunningApplication, AXUIElement, PasteTarget.Selection?) -> Void)? = nil) -> PasteTarget? {
        func unavailable(_ reason: PasteDiagnostics.Reason, axError: AXError? = nil) -> PasteTarget? {
            if let stage {
                PasteDiagnostics.record(stage, reason, axError: axError?.rawValue)
            }
            return nil
        }

        guard hasAccessibilityPermission else {
            return unavailable(.accessibilityDenied)
        }
        guard let app = NSWorkspace.shared.frontmostApplication else {
            return unavailable(.noFrontmostApp)
        }
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            return unavailable(.frontmostAppIsVoiceHatch)
        }
        guard !app.isTerminated else {
            return unavailable(.frontmostAppTerminated)
        }
        let pid = app.processIdentifier
        guard expectedPID == nil || expectedPID == pid else {
            return unavailable(.frontmostAppChanged)
        }

        let field: AXUIElement
        switch AccessibilityFocus.focusedElement(in: pid) {
        case .success(let element):
            field = element
        case .failure(.unavailable(let status)):
            if let stage, status == .noValue || status == .attributeUnsupported {
                recordApplicationFocus(pid: pid, stage: stage)
            }
            return unavailable(.systemFocusedElementUnavailable, axError: status)
        case .failure(.invalidElement):
            return unavailable(.invalidFocusedElement)
        case .failure(.pidUnavailable(let status)):
            return unavailable(.elementPIDUnavailable, axError: status)
        case .failure(.differentApplication):
            return unavailable(.elementFromDifferentApp)
        }
        if let reason = editabilityFailure(field) {
            onCapture?(app, field, nil)
            return unavailable(reason)
        }

        let selection = selectedRange(field)
        // AX queries can outlast the focus they describe. Require the same
        // element again after reading its metadata, even within one app.
        guard case .success(let current) = AccessibilityFocus.focusedElement(in: pid),
              CFEqual(current, field) else {
            return unavailable(.focusedElementChanged)
        }
        guard !app.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            return unavailable(.frontmostAppChanged)
        }
        onCapture?(app, field, selection)
        return PasteTarget(pid: pid, element: field, selection: selection)
    }

    private func recordApplicationFocus(pid: pid_t, stage: PasteDiagnostics.Stage) {
        // Compare the providers without using an application-local candidate
        // when macOS has no system-wide keyboard focus to validate it against.
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid),
                                                   kAXFocusedUIElementAttribute as CFString, &value)
        if status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
            PasteDiagnostics.record(stage, .applicationFocusPresent)
        } else {
            PasteDiagnostics.record(stage, .focusedElementUnavailable, axError: status.rawValue)
        }
    }

    func isPasteTargetFocused(_ target: PasteTarget) -> Bool {
        isPasteTargetFocused(target, stage: .delivery)
    }

    private func isPasteTargetFocused(_ target: PasteTarget, stage: PasteDiagnostics.Stage) -> Bool {
        guard let current = focusedEditableTarget(diagnosticStage: stage, expectedPID: target.pid) else { return false }
        guard CFEqual(current.element, target.element) else {
            PasteDiagnostics.record(stage, .focusedElementChanged)
            return false
        }
        guard current.selection == target.selection else {
            PasteDiagnostics.record(stage, .selectionChanged)
            return false
        }
        return true
    }

    func writeClipboard(_ text: String) throws {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else {
            throw ConfigurationError("Could not write to the clipboard")
        }
        clipboardChangeCount = pasteboard.changeCount

        // The user can still use this result while granting Accessibility
        // for future recordings. Never prompt while the microphone is active.
        if !hasAccessibilityPermission && !didPrompt {
            didPrompt = true
            DispatchQueue.main.async { [weak self] in self?.requestPermission() }
        }
    }

    func postPaste(to target: PasteTarget, text: String) async -> Bool {
        func blocked(_ reason: PasteDiagnostics.Reason) -> Bool {
            PasteDiagnostics.record(.preflight, reason)
            return false
        }

        // A stop hotkey arrives on key-down. Do not send Cmd-V while the
        // user is still physically holding Ctrl/Option (or another modifier).
        let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        let deadline = ContinuousClock.now + .seconds(1)
        while !CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty {
            guard !Task.isCancelled else { return blocked(.cancelled) }
            guard ContinuousClock.now < deadline else { return blocked(.modifiersHeld) }
            do { try await Task.sleep(nanoseconds: 25_000_000) }
            catch { return blocked(.cancelled) }
        }

        // AXSelectedText setters can acknowledge success without inserting
        // anything in web/Electron text editors. Always perform real Paste
        // through the keyboard event stream instead.
        do { try await Task.sleep(nanoseconds: 80_000_000) }
        catch { return blocked(.cancelled) }
        guard !Task.isCancelled else { return blocked(.cancelled) }
        guard hasAccessibilityPermission else { return blocked(.accessibilityDenied) }
        guard CGPreflightPostEventAccess() else { return blocked(.eventPostingDenied) }
        guard !IsSecureEventInputEnabled() else { return blocked(.secureEventInput) }
        guard CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty else {
            return blocked(.modifiersReengaged)
        }
        guard let source = CGEventSource(stateID: .hidSystemState) else { return blocked(.eventSourceUnavailable) }
        guard let commandDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Command), keyDown: true),
              let vDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let vUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false),
              let commandUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Command), keyDown: false) else {
            return blocked(.pasteEventUnavailable)
        }
        guard isPasteTargetFocused(target, stage: .preflight) else { return false }
        guard NSPasteboard.general.changeCount == clipboardChangeCount else { return blocked(.clipboardChanged) }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid else {
            return blocked(.frontmostAppChanged)
        }

        commandDown.flags = .maskCommand
        vDown.flags = .maskCommand
        vUp.flags = .maskCommand
        commandUp.flags = []
        commandDown.post(tap: .cghidEventTap)
        vDown.post(tap: .cghidEventTap)
        vUp.post(tap: .cghidEventTap)
        commandUp.post(tap: .cghidEventTap)

        // When the editor exposes selection metadata, confirm that insertion
        // changed the caret. Never retry automatically: delayed editors may
        // already have accepted the first paste.
        guard let before = target.selection else {
            PasteDiagnostics.record(.confirmation, .selectionUnavailableBeforePaste)
            return true
        }
        var didReadSelection = false
        for _ in 0..<5 {
            do { try await Task.sleep(nanoseconds: 80_000_000) }
            catch {
                PasteDiagnostics.record(.confirmation, .cancelled)
                return false
            }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid else {
                PasteDiagnostics.record(.confirmation, .frontmostAppChanged)
                return true
            }
            if let current = selectedRange(target.element) {
                if current != before { return true }
                didReadSelection = true
            }
        }
        PasteDiagnostics.record(.confirmation, didReadSelection ? .selectionUnchanged : .selectionUnavailableAfterPaste)
        return false
    }

    private func editabilityFailure(_ field: AXUIElement) -> PasteDiagnostics.Reason? {
        guard let role = attribute(field, kAXRoleAttribute) as? String else { return .roleUnavailable }
        let subrole = attribute(field, kAXSubroleAttribute) as? String
        guard subrole != kAXSecureTextFieldSubrole else { return .secureField }
        guard (attribute(field, kAXEnabledAttribute) as? Bool) != false else { return .disabledField }
        guard (attribute(field, "AXProtectedContent") as? Bool) != true else { return .protectedField }

        let editable = attribute(field, "AXEditable") as? Bool
        guard editable != false else { return .explicitlyReadOnly }
        let textRoles = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]
        if textRoles.contains(role) {
            return editable == true || settable(field, kAXValueAttribute) || settable(field, kAXSelectedTextAttribute)
                ? nil : .editabilityUnproven
        }
        // Rich-text editors sometimes expose an editable group or web area
        // instead of AXTextArea. Require positive evidence of text editing.
        guard role == "AXWebArea" || role == kAXGroupRole else { return .unsupportedRole }
        return editable == true || settable(field, kAXSelectedTextAttribute) ? nil : .editabilityUnproven
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func settable(_ element: AXUIElement, _ name: String) -> Bool {
        var result: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, name as CFString, &result) == .success && result.boolValue
    }

    private func selectedRange(_ element: AXUIElement) -> PasteTarget.Selection? {
        guard let raw = attribute(element, kAXSelectedTextRangeAttribute),
              CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = raw as! AXValue
        var range = CFRange()
        guard AXValueGetValue(value, .cfRange, &range) else { return nil }
        return .init(location: range.location, length: range.length)
    }
}
