import ApplicationServices
import Foundation

enum InsertionContextReader {
    /// AX ranges count UTF-16 units. Never request AXValue or a range spanning a selection,
    /// even if the target doesn't support AXStringForRange.
    static func context(selection: CFRange, count: Int, read: (CFRange) -> String?) -> InsertionContext? {
        guard selection.location >= 0, selection.location <= count, selection.length >= 0,
              selection.length <= count - selection.location else { return nil }
        let end = selection.location + selection.length
        let left = min(16, selection.location), right = min(16, count - end)
        guard let before = left == 0 ? "" : read(CFRange(location: selection.location - left, length: left)),
              let after = right == 0 ? "" : read(CFRange(location: end, length: right)),
              before.utf16.count == left, after.utf16.count == right else { return nil }
        return InsertionContext(before: before, after: after)
    }

    /// Run off the main actor during the hold. Slow, secure and unsupported fields
    /// simply get the ordinary paste. No AX calls are made by the paste path.
    static func read(pid: pid_t) -> InsertionContext? {
        let app = AXUIElementCreateApplication(pid)
        let timeout: Float = 0.05
        func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            guard !Task.isCancelled else { return nil }
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
            return value
        }
        guard AXUIElementSetMessagingTimeout(app, timeout) == .success,
              let focused = attribute(app, kAXFocusedUIElementAttribute),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let field = focused as! AXUIElement
        guard AXUIElementSetMessagingTimeout(field, timeout) == .success,
              let role = attribute(field, kAXRoleAttribute) as? String,
              role == kAXTextFieldRole || role == kAXTextAreaRole else { return nil }
        var subrole: CFTypeRef?
        switch AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &subrole) {
        case .success:
            guard let name = subrole as? String, name != kAXSecureTextFieldSubrole else { return nil }
        case .noValue, .attributeUnsupported: break
        default: return nil
        }
        var selection = CFRange()
        guard let selected = attribute(field, kAXSelectedTextRangeAttribute),
              CFGetTypeID(selected) == AXValueGetTypeID(),
              AXValueGetValue(selected as! AXValue, .cfRange, &selection),
              let count = attribute(field, kAXNumberOfCharactersAttribute) as? Int else { return nil }
        return context(selection: selection, count: count) { range in
            var range = range, value: CFTypeRef?
            guard !Task.isCancelled, let parameter = AXValueCreate(.cfRange, &range),
                  AXUIElementCopyParameterizedAttributeValue(field, kAXStringForRangeParameterizedAttribute as CFString,
                                                            parameter, &value) == .success else { return nil }
            return value as? String
        }
    }
}
