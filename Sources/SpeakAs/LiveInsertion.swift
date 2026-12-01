import ApplicationServices
import Foundation

@MainActor
protocol InsertionTarget: AnyObject {
    var isFocused: Bool { get }
    var value: String? { get }
    var selection: CFRange? { get }
    var canReplaceSelection: Bool { get }
    func select(_ range: CFRange) -> Bool
    func replaceSelection(with text: String) -> Bool
}

/// Owns one pinned target and disables writes after the first failed check.
@MainActor
final class ManagedTarget {
    private var target: (any InsertionTarget)?
    private var expected: String
    private var range: CFRange

    convenience init?() {
        guard let target = SystemInsertionTarget.pinFocusedElement() else { return nil }
        self.init(target: target)
    }

    init?(target: any InsertionTarget) {
        guard let value = target.value, let range = target.selection,
              TextReplacement.stringRange(range, in: value) != nil else { return nil }
        self.target = target
        self.expected = value
        self.range = range
    }

    func replace(with text: String) -> Bool {
        guard let target else { return false }
        guard target.isFocused,
              hasValue(expected, in: target),
              let next = TextReplacement.replacing(expected, range: range, with: text),
              target.canReplaceSelection,
              target.select(range),
              let selection = target.selection,
              selection.location == range.location, selection.length == range.length,
              target.isFocused,
              hasValue(expected, in: target),
              target.replaceSelection(with: text),
              hasValue(next, in: target)
        else {
            self.target = nil
            return false
        }

        expected = next
        range.length = text.utf16.count
        return true
    }

    private func hasValue(_ expected: String, in target: any InsertionTarget) -> Bool {
        target.value?.utf16.elementsEqual(expected.utf16) == true
    }
}

@MainActor
private final class SystemInsertionTarget: InsertionTarget {
    private let element: AXUIElement

    private init(element: AXUIElement) {
        self.element = element
    }

    static func pinFocusedElement() -> SystemInsertionTarget? {
        guard AXIsProcessTrusted(), let element = focusedElement() else { return nil }
        let target = SystemInsertionTarget(element: element)
        guard (target.attribute(kAXSubroleAttribute) as? String) != kAXSecureTextFieldSubrole else { return nil }
        return target
    }

    var isFocused: Bool {
        guard let focused = Self.focusedElement() else { return false }
        return CFEqual(focused, element)
    }

    var value: String? {
        attribute(kAXValueAttribute) as? String
    }

    var selection: CFRange? {
        guard let object = attribute(kAXSelectedTextRangeAttribute),
              CFGetTypeID(object) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(object as! AXValue, .cfRange, &range) else { return nil }
        return range
    }

    var canReplaceSelection: Bool {
        isSettable(kAXSelectedTextRangeAttribute) && isSettable(kAXSelectedTextAttribute)
    }

    func select(_ range: CFRange) -> Bool {
        var range = range
        guard let value = AXValueCreate(.cfRange, &range) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    func replaceSelection(with text: String) -> Bool {
        AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }

    private func attribute(_ name: String) -> CFTypeRef? {
        var object: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &object) == .success else { return nil }
        return object
    }

    private func isSettable(_ name: String) -> Bool {
        var writable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, name as CFString, &writable) == .success && writable.boolValue
    }

    private static func focusedElement() -> AXUIElement? {
        var object: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as CFString, &object
        ) == .success, let object, CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
        return (object as! AXUIElement)
    }
}
