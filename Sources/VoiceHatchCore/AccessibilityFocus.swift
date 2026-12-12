import ApplicationServices

package enum AccessibilityFocus {
    package enum LookupError: Error {
        case unavailable(AXError)
        case invalidElement
        case pidUnavailable(AXError)
        case differentApplication
    }

    package static func prepareApplication(in pid: pid_t) -> AXError {
        // Chromium and Electron initialize native accessibility when an
        // assistive client reads the application role.
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXRoleAttribute as CFString, &role)
    }

    package static func focusedElement(in pid: pid_t, read: (AXUIElement) -> (AXError, CFTypeRef?) = {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue($0, kAXFocusedUIElementAttribute as CFString, &value)
        return (status, value)
    }) -> Result<AXUIElement, LookupError> {
        // A frontmost app can expose stale or missing application-local focus.
        // Read macOS keyboard focus and then verify it belongs to that app.
        let (status, value) = read(AXUIElementCreateSystemWide())
        guard status == .success, let value else { return .failure(.unavailable(status)) }
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return .failure(.invalidElement) }
        let element = value as! AXUIElement
        var ownerPID: pid_t = 0
        let pidStatus = AXUIElementGetPid(element, &ownerPID)
        guard pidStatus == .success else { return .failure(.pidUnavailable(pidStatus)) }
        guard ownerPID == pid else { return .failure(.differentApplication) }
        return .success(element)
    }
}
