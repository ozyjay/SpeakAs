import Foundation

struct RevisionItem: Equatable {
    enum Kind: String, Equatable {
        case fact
        case task
    }

    let id: Int
    let kind: Kind
    var text: String
    var version = 1
    var group: String?
    var evidenceIDs: [Int] = []
}

enum RevisionEdit: Equatable {
    case add(RevisionItem.Kind, String)
    case update(id: Int, text: String)
    case remove(id: Int)
}

enum RevisionError: LocalizedError {
    case invalidEdit
    case invalidTarget(Int)
    case modelUnavailable
    case emptyCustomOutput

    var errorDescription: String? {
        switch self {
        case .invalidEdit: "The model proposed an invalid edit."
        case .invalidTarget(let id): "The model targeted an unknown item or edited item \(id) twice."
        case .modelUnavailable: "The local Apple Intelligence model is unavailable."
        case .emptyCustomOutput: "The model returned an empty custom layout."
        }
    }
}

struct RevisionDocument: Equatable {
    private(set) var items: [RevisionItem] = []
    private var nextID = 1

    /// Apply the whole batch to a copy. Invalid proposals leave the original intact.
    func applying(_ edits: [RevisionEdit]) throws -> RevisionDocument {
        var draft = self
        var editedIDs = Set<Int>()
        for edit in edits {
            _ = try draft.apply(edit, before: nextID, editedIDs: &editedIDs)
        }
        return draft
    }

    var modelInput: String {
        items.map { item in
            let group = item.group.map { " / \($0)" } ?? ""
            return "\(item.id) [\(item.kind.rawValue)\(group)]: \(item.text)"
        }.joined(separator: "\n")
    }

    func applyingSemantic(_ edits: [SemanticEdit]) throws -> RevisionDocument {
        var draft = self
        var editedIDs = Set<Int>()
        for action in edits {
            let index: Int?
            if let edit = action.edit {
                index = try draft.apply(edit, before: nextID, editedIDs: &editedIDs)
            } else if let target = action.target {
                index = try draft.indexForEdit(target, before: nextID, editedIDs: &editedIDs)
            } else {
                throw RevisionError.invalidEdit
            }
            guard let index else { continue }
            var item = draft.items[index]
            if let group = action.group {
                item.group = draft.items.compactMap(\.group).first {
                    $0.caseInsensitiveCompare(group) == .orderedSame
                } ?? group
            }
            if item.id < nextID {
                guard item != items.first(where: { $0.id == item.id }) else { continue }
                item.version += 1
            }
            item.evidenceIDs.append(action.sourceID)
            draft.items[index] = item
        }
        return draft
    }

    /// Return the changed index when the edit leaves an item in the document.
    private mutating func apply(_ edit: RevisionEdit, before firstNewID: Int, editedIDs: inout Set<Int>) throws -> Int? {
        switch edit {
        case .add(let kind, let text):
            let text = try Self.itemText(text)
            let key = Self.duplicateKey(text)
            guard !items.contains(where: { $0.kind == kind && Self.duplicateKey($0.text) == key }) else { return nil }
            items.append(RevisionItem(id: nextID, kind: kind, text: text))
            nextID += 1
            return items.count - 1
        case .update(let id, let text):
            let index = try indexForEdit(id, before: firstNewID, editedIDs: &editedIDs)
            items[index].text = try Self.itemText(text)
            return index
        case .remove(let id):
            let index = try indexForEdit(id, before: firstNewID, editedIDs: &editedIDs)
            items.remove(at: index)
            return nil
        }
    }

    mutating func reserveIDs(from newer: RevisionDocument) {
        nextID = max(nextID, newer.nextID)
    }

    func renderBuiltIn(_ format: CaptureFormat) -> String {
        let preferTasks = format == .outline || format == .tasks
        let taskKeys = preferTasks ? Set(items.filter { $0.kind == .task }.map { Self.duplicateKey($0.text) }) : []
        var seen = Set<String>()
        let visible = items.filter { item in
            let key = Self.duplicateKey(item.text)
            if item.kind == .fact, taskKeys.contains(key) { return false }
            return seen.insert(key).inserted
        }

        switch format {
        case .bullets, .custom:
            return grouped(visible).flatMap { $0 }.map { "• \($0.text)" }.joined(separator: "\n")
        case .prose:
            return grouped(visible).flatMap { $0 }.map { item in
                guard let last = item.text.last, !".?!".contains(last) else { return item.text }
                return item.text + "."
            }.joined(separator: " ")
        case .outline:
            return [
                section("Notes", items: visible, kind: .fact, prefix: "  • "),
                section("Action items", items: visible, kind: .task, prefix: "  • "),
            ].compactMap { $0 }.joined(separator: "\n\n")
        case .tasks:
            return [
                section("Action items", items: visible, kind: .task, prefix: "[ ] "),
                section("Notes", items: visible, kind: .fact, prefix: "• "),
            ].compactMap { $0 }.joined(separator: "\n\n")
        }
    }

    private func section(_ title: String, items: [RevisionItem], kind: RevisionItem.Kind, prefix: String) -> String? {
        let lines = grouped(items.filter { $0.kind == kind }).flatMap { group in
            let heading = group.first?.group.map { ["  \($0)"] } ?? []
            return heading + group.map { prefix + $0.text }
        }
        return lines.isEmpty ? nil : ([title] + lines).joined(separator: "\n")
    }

    private func grouped(_ items: [RevisionItem]) -> [[RevisionItem]] {
        var groups: [[RevisionItem]] = []
        var positions: [String: Int] = [:]
        for item in items {
            if let name = item.group {
                if let position = positions[name] {
                    groups[position].append(item)
                    continue
                }
                positions[name] = groups.count
            }
            groups.append([item])
        }
        return groups
    }

    private func indexForEdit(_ id: Int, before firstNewID: Int, editedIDs: inout Set<Int>) throws -> Int {
        guard id < firstNewID, editedIDs.insert(id).inserted,
              let index = items.firstIndex(where: { $0.id == id }) else {
            throw RevisionError.invalidTarget(id)
        }
        return index
    }

    private static func itemText(_ text: String) throws -> String {
        let text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty else { throw RevisionError.invalidEdit }
        return text
    }

    private static func duplicateKey(_ text: String) -> String {
        let lowercased = text.lowercased()
        guard lowercased.hasSuffix("."), !lowercased.hasSuffix("..") else { return lowercased }
        let withoutPeriod = String(lowercased.dropLast())
        return withoutPeriod.isEmpty ? lowercased : withoutPeriod
    }
}
