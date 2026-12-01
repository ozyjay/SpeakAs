import CoreFoundation
import Foundation

enum CaptureFormat: String, CaseIterable, Identifiable {
    case bullets = "Bullet points"
    case prose = "Prose"
    case outline = "Outline"
    case tasks = "Action items"
    case custom = "Custom"

    var id: String { rawValue }
}

struct RevisionPresentation: Equatable {
    let format: CaptureFormat
    let custom: String

    init?(format: CaptureFormat, custom: String = "") {
        self.format = format
        self.custom = format == .custom ? custom.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        guard format != .custom || !self.custom.isEmpty else { return nil }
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

struct RevisionSnapshot: Equatable {
    var document = RevisionDocument()
    var presentation: RevisionPresentation?
    var output = ""
}

struct RevisionHistory {
    private var snapshots: [RevisionSnapshot] = []

    mutating func record(previous: RevisionSnapshot, next: RevisionSnapshot) -> Bool {
        guard previous.document != next.document || previous.output != next.output else { return false }
        snapshots.append(previous)
        return true
    }

    mutating func undo() -> RevisionSnapshot? {
        snapshots.popLast()
    }

    mutating func removeAll() {
        snapshots.removeAll()
    }
}

enum TextReplacement {
    static func stringRange(_ range: CFRange, in value: String) -> Range<String.Index>? {
        let utf16 = value.utf16
        let utf16Length = utf16.count
        guard range.location >= 0,
              range.length >= 0,
              range.location <= utf16Length,
              range.length <= utf16Length - range.location else { return nil }
        let lower = utf16.index(utf16.startIndex, offsetBy: range.location)
        let upper = utf16.index(lower, offsetBy: range.length)
        guard let start = String.Index(lower, within: value),
              let end = String.Index(upper, within: value) else { return nil }
        return start..<end
    }

    static func replacing(_ value: String, range: CFRange, with replacement: String) -> String? {
        guard let range = stringRange(range, in: value) else { return nil }
        var result = value
        result.replaceSubrange(range, with: replacement)
        return result
    }
}
