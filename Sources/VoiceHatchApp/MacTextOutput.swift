import AppKit
import ApplicationServices
import Carbon.HIToolbox
import VoiceHatchCore

/// Identity and insertion-point metadata only. We never read the field's
/// contents, selected text, or the application's document.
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
    private var focusDiagnostic = ""
    private(set) var pasteDiagnostic: String?

    #if DEBUG
    func logPermissionStatus() {
        log("Accessibility trusted: \(hasAccessibilityPermission), event posting: \(CGPreflightPostEventAccess())")
    }
    #endif

    private func log(_ message: String) {
        #if DEBUG
        FileHandle.standardError.write(Data(("VoiceHatch output: " + message + "\n").utf8))
        #endif
    }

    var hasAccessibilityPermission: Bool { AXIsProcessTrusted() }

    func requestPermission() {
        guard !hasAccessibilityPermission else { return }
        didPrompt = true
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    func focusedEditableTarget() -> PasteTarget? {
        focusDiagnostic = ""
        guard hasAccessibilityPermission else {
            focusDiagnostic = "Accessibility permission unavailable"
            log(focusDiagnostic)
            return nil
        }
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !app.isTerminated else {
            focusDiagnostic = "No other application focused"
            log(focusDiagnostic)
            return nil
        }
        let pid = app.processIdentifier
        let application = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(application, 0.20)
        guard let raw = attribute(application, kAXFocusedUIElementAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else {
            focusDiagnostic = "Focused element unavailable"
            log(focusDiagnostic)
            return nil
        }
        let field = raw as! AXUIElement
        // Bound slow/unresponsive Accessibility implementations.
        _ = AXUIElementSetMessagingTimeout(field, 0.20)
        var fieldPID: pid_t = 0
        guard AXUIElementGetPid(field, &fieldPID) == .success, fieldPID == pid,
              isEditable(field) else {
            focusDiagnostic = "No editable text field detected"
            log(focusDiagnostic)
            return nil
        }

        // Recheck that the application did not change during AX queries.
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            focusDiagnostic = "Application focus changed"
            log(focusDiagnostic)
            return nil
        }
        log("Editable field captured (role: \(attribute(field, kAXRoleAttribute) as? String ?? "unknown"))")
        return PasteTarget(pid: pid, element: field, selection: selectedRange(field))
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

    func reportFallback(_ reason: PasteFallback) {
        switch reason {
        case .noInitialTarget:
            pasteDiagnostic = focusDiagnostic.isEmpty ? "No editable field at start" : focusDiagnostic
        case .changedTarget:
            pasteDiagnostic = focusDiagnostic.isEmpty ? "Original field or selection changed" : focusDiagnostic
        case .insertionFailed:
            if pasteDiagnostic == nil { pasteDiagnostic = "Paste unavailable" }
        }
        log("Clipboard fallback: " + (pasteDiagnostic ?? "unknown reason"))
    }

    func postPaste(to target: PasteTarget, text: String) async -> Bool {
        pasteDiagnostic = nil

        // A stop hotkey arrives on key-down. Do not send Cmd-V while the
        // user is still physically holding Ctrl/Option (or another modifier).
        let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        let deadline = ContinuousClock.now + .seconds(1)
        while !CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty {
            guard !Task.isCancelled, ContinuousClock.now < deadline else {
                pasteDiagnostic = "Dictation shortcut keys still held"
                return false
            }
            do { try await Task.sleep(nanoseconds: 25_000_000) }
            catch { return false }
        }

        // AXSelectedText setters can acknowledge success without inserting
        // anything in web/Electron text editors. Always perform real Paste
        // through the keyboard event stream instead.
        do { try await Task.sleep(nanoseconds: 80_000_000) }
        catch { return false }
        guard !Task.isCancelled, hasAccessibilityPermission, CGPreflightPostEventAccess(),
              !IsSecureEventInputEnabled(),
              CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty,
              let source = CGEventSource(stateID: .hidSystemState),
              let commandDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Command), keyDown: true),
              let vDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let vUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false),
              let commandUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Command), keyDown: false),
              focusedEditableTarget() == target,
              NSPasteboard.general.changeCount == clipboardChangeCount,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid else {
            pasteDiagnostic = "Paste shortcut unavailable or focus changed"
            return false
        }

        commandDown.flags = .maskCommand
        vDown.flags = .maskCommand
        vUp.flags = .maskCommand
        commandUp.flags = []
        commandDown.post(tap: .cghidEventTap)
        vDown.post(tap: .cghidEventTap)
        vUp.post(tap: .cghidEventTap)
        commandUp.post(tap: .cghidEventTap)
        log("Posted ordinary Cmd-V to verified focused text field")

        // When the editor exposes selection metadata, confirm that insertion
        // changed the caret. Never retry automatically: delayed editors may
        // already have accepted the first paste.
        guard let before = target.selection else {
            log("Paste dispatched; selection metadata unavailable")
            return true
        }
        for _ in 0..<5 {
            do { try await Task.sleep(nanoseconds: 80_000_000) }
            catch { return false }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid else {
                log("Focus changed after paste dispatch")
                return true
            }
            if let current = selectedRange(target.element), current != before {
                log("Paste confirmed by changed text selection")
                return true
            }
        }
        pasteDiagnostic = "Paste sent but insertion not confirmed"
        log(pasteDiagnostic!)
        return false
    }

    private func isEditable(_ field: AXUIElement) -> Bool {
        guard let role = attribute(field, kAXRoleAttribute) as? String else { return false }
        let subrole = attribute(field, kAXSubroleAttribute) as? String
        guard subrole != kAXSecureTextFieldSubrole,
              (attribute(field, kAXEnabledAttribute) as? Bool) != false,
              (attribute(field, "AXProtectedContent") as? Bool) != true else { return false }

        let editable = attribute(field, "AXEditable") as? Bool
        guard editable != false else { return false }
        let textRoles = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]
        let isTextRole = textRoles.contains(role)
        // Some web editors expose the focused contenteditable area rather
        // than a text field role. Require explicit editability in this case.
        if isTextRole {
            return editable == true || settable(field, kAXValueAttribute) || settable(field, kAXSelectedTextAttribute)
        }
        // Rich-text editors sometimes expose an editable group or web area
        // instead of AXTextArea. Require positive evidence of text editing.
        return (role == "AXWebArea" || role == kAXGroupRole) &&
            (editable == true || settable(field, kAXSelectedTextAttribute))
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
