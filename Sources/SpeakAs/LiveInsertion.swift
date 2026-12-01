import ApplicationServices
import Foundation
import OSLog

enum InsertionFailure: String, Error {
    case permissionDenied, noFocusedElement, secureField, unreadableText, invalidSelection
    case focusChanged, textChanged, selectionNotWritable, selectionWriteFailed
    case selectionDidNotMatch, textWriteFailed, textDidNotMatch

    var message: String {
        switch self {
        case .permissionDenied: "Grant SpeakAs Accessibility permission in System Settings."
        case .noFocusedElement: "Focus a plain-text field before starting."
        case .secureField: "Secure fields are unsupported."
        case .unreadableText: "SpeakAs couldn’t read the target’s text."
        case .invalidSelection: "SpeakAs couldn’t read a valid text selection."
        case .focusChanged: "The target field lost focus."
        case .textChanged: "The target text changed outside SpeakAs."
        case .selectionNotWritable: "This field doesn’t allow Accessibility text replacement."
        case .selectionWriteFailed: "The target refused the selection."
        case .selectionDidNotMatch: "The target returned a different selection."
        case .textWriteFailed: "The target refused the replacement text."
        case .textDidNotMatch: "The resulting text couldn’t be verified. Check the target before retrying."
        }
    }
}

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
    private(set) var failure: InsertionFailure?

    convenience init() throws {
        try self.init(target: SystemInsertionTarget.pinFocusedElement())
    }

    init(target: any InsertionTarget) throws {
        guard let value = target.value else { throw InsertionFailure.unreadableText }
        guard let range = target.selection, TextReplacement.stringRange(range, in: value) != nil
        else { throw InsertionFailure.invalidSelection }
        self.target = target
        self.expected = value
        self.range = range
    }

    func replace(with text: String) -> Bool {
        guard let target else { return false }
        guard target.isFocused else { return stop(.focusChanged) }
        guard hasValue(expected, in: target) else { return stop(.textChanged) }
        guard let next = TextReplacement.replacing(expected, range: range, with: text)
        else { return stop(.invalidSelection) }
        guard target.canReplaceSelection else { return stop(.selectionNotWritable) }
        guard target.select(range) else { return stop(.selectionWriteFailed) }
        guard let selection = target.selection,
              selection.location == range.location, selection.length == range.length
        else { return stop(.selectionDidNotMatch) }
        guard target.isFocused else { return stop(.focusChanged) }
        guard hasValue(expected, in: target) else { return stop(.textChanged) }
        guard target.replaceSelection(with: text) else { return stop(.textWriteFailed) }
        guard hasValue(next, in: target) else { return stop(.textDidNotMatch) }

        expected = next
        range.length = text.utf16.count
        return true
    }

    private func stop(_ failure: InsertionFailure) -> Bool {
        self.failure = failure
        target = nil
        return false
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

    static func pinFocusedElement() throws -> SystemInsertionTarget {
        guard AXIsProcessTrusted() else { throw InsertionFailure.permissionDenied }
        guard let element = focusedElement() else { throw InsertionFailure.noFocusedElement }
        let target = SystemInsertionTarget(element: element)
        guard (target.attribute(kAXSubroleAttribute) as? String) != kAXSecureTextFieldSubrole
        else { throw InsertionFailure.secureField }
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
        return setAttribute(kAXSelectedTextRangeAttribute, value: value)
    }

    func replaceSelection(with text: String) -> Bool {
        setAttribute(kAXSelectedTextAttribute, value: text as CFString)
    }

    private func setAttribute(_ name: String, value: CFTypeRef) -> Bool {
        let result = AXUIElementSetAttributeValue(element, name as CFString, value)
        if result != .success {
            Diagnostics.insertion.info("AX set \(name, privacy: .public) failed (\(result.rawValue))")
        }
        return result == .success
    }

    private func attribute(_ name: String) -> CFTypeRef? {
        var object: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, name as CFString, &object)
        guard result == .success else {
            Diagnostics.insertion.info("AX read \(name, privacy: .public) failed (\(result.rawValue))")
            return nil
        }
        return object
    }

    private func isSettable(_ name: String) -> Bool {
        var writable = DarwinBoolean(false)
        let result = AXUIElementIsAttributeSettable(element, name as CFString, &writable)
        if result != .success || !writable.boolValue {
            Diagnostics.insertion.info("AX attribute \(name, privacy: .public) not writable (\(result.rawValue))")
        }
        return result == .success && writable.boolValue
    }

    private static func focusedElement() -> AXUIElement? {
        var object: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as CFString, &object
        ) == .success, let object, CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
        return (object as! AXUIElement)
    }
}
