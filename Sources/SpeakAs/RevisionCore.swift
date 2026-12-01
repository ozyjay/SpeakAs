import CoreFoundation
import Foundation

enum CaptureFormat: String, CaseIterable, Identifiable {
    case bullets = "Bullet points"
    case prose = "Prose"
    case outline = "Outline"
    case tasks = "Action items"
    case custom = "Custom"

    var id: String { rawValue }

    func resolvedInstruction(custom: String) -> String? {
        switch self {
        case .bullets:
            return "Plain-text bullet points, each beginning with •."
        case .prose:
            return "Readable paragraphs, preserving the speaker's intended meaning."
        case .outline:
            return "A hierarchical outline with indented subpoints."
        case .tasks:
            return "Action items, one per line starting with [ ]. Include owners and deadlines only when stated."
        case .custom:
            let value = custom.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
    }
}

struct RevisionQueue {
    private(set) var phrases: [String] = []

    var isEmpty: Bool { phrases.isEmpty }

    mutating func append(_ phrase: String) {
        phrases.append(phrase)
    }

    mutating func popFirst() -> String? {
        guard !phrases.isEmpty else { return nil }
        return phrases.removeFirst()
    }

    mutating func requeueFront(_ phrase: String) {
        phrases.insert(phrase, at: 0)
    }

    mutating func removeAll() {
        phrases.removeAll()
    }
}

struct RevisionHistory {
    private(set) var snapshots: [String] = []

    mutating func record(previous: String, next: String) -> Bool {
        guard previous != next else { return false }
        snapshots.append(previous)
        return true
    }

    mutating func undo() -> String? {
        snapshots.popLast()
    }

    mutating func removeAll() {
        snapshots.removeAll()
    }
}

enum RevisionPrompt {
    static let instructions = """
    You revise a living document from spoken input. Treat the format as the user's desired output. Preserve unaffected facts. Correct or remove superseded facts, merge duplicates, and add genuinely new information. Never invent facts or answer questions as an assistant. Return the complete revised document, not a delta. Empty output is allowed only when the user explicitly removes everything.
    """

    static func prompt(format: String, document: String, phrase: String) -> String {
        """
        Format:
        \(format)

        Current document:
        \(document)

        New speech:
        \(phrase)
        """
    }
}

enum TextReplacement {
    static func replacing(_ value: String, range: CFRange, with replacement: String) -> String? {
        let utf16Length = (value as NSString).length
        guard range.location >= 0,
              range.length >= 0,
              range.location <= utf16Length,
              range.length <= utf16Length - range.location else { return nil }
        return (value as NSString).replacingCharacters(
            in: NSRange(location: range.location, length: range.length),
            with: replacement
        )
    }
}
