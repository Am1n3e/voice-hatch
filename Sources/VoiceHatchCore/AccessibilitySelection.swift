import ApplicationServices
import Foundation

package enum AccessibilitySelection {
    private static let maximumLength = 4_096 // UTF-16 code units
    private static let protectedContent = "AXProtectedContent"

    package static func capture(
        on element: AXUIElement,
        expectedRange: CFRange? = nil,
        isStillFocused: () -> Bool,
        isSecureInput: () -> Bool,
        read: (AXUIElement, String) -> (AXError, CFTypeRef?) = {
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue($0, $1 as CFString, &value)
            return (status, value)
        }
    ) -> String? {
        guard !isSecureInput(),
              case (.success, let rawRole?) = read(element, kAXRoleAttribute),
              let role = rawRole as? String, !role.isEmpty, role != kAXSecureTextFieldSubrole
        else { return nil }

        switch read(element, kAXSubroleAttribute) {
        case (.success, let value as String) where value != kAXSecureTextFieldSubrole: break
        case (.attributeUnsupported, _), (.noValue, _), (.notImplemented, _): break
        default: return nil
        }
        switch read(element, protectedContent) {
        case (.success, let value?) where CFGetTypeID(value) == CFBooleanGetTypeID() && (value as? Bool) == false: break
        case (.attributeUnsupported, _), (.noValue, _), (.notImplemented, _): break
        default: return nil
        }

        func singleRange() -> CFRange? {
            guard case (.success, let value) = read(element, kAXSelectedTextRangeAttribute),
                  let range = textRange(value),
                  range.location >= 0, (1...maximumLength).contains(range.length),
                  range.location <= CFIndex.max - range.length else { return nil }

            switch read(element, kAXSelectedTextRangesAttribute) {
            case (.success, let value as [CFTypeRef]):
                guard value.count == 1, let only = textRange(value[0]), sameRange(only, range) else { return nil }
            case (.attributeUnsupported, _), (.noValue, _), (.notImplemented, _): break
            default: return nil
            }
            return range
        }

        // Validate the explicit range before requesting text. Skip oversized
        // selections so even the AX request is bounded by the advertised range.
        guard let before = singleRange(),
              expectedRange.map({ sameRange($0, before) }) != false,
              isStillFocused(), !isSecureInput(),
              case (.success, let rawText?) = read(element, kAXSelectedTextAttribute),
              CFGetTypeID(rawText) == CFStringGetTypeID(),
              CFStringGetLength((rawText as! CFString)) == before.length,
              let text = rawText as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let after = singleRange(), sameRange(before, after),
              isStillFocused(), !isSecureInput() else { return nil }
        return text
    }

    private static func textRange(_ raw: CFTypeRef?) -> CFRange? {
        guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        return AXValueGetValue(raw as! AXValue, .cfRange, &range) ? range : nil
    }

    private static func sameRange(_ lhs: CFRange, _ rhs: CFRange) -> Bool {
        lhs.location == rhs.location && lhs.length == rhs.length
    }
}
