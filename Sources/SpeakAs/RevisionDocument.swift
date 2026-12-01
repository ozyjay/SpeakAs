import Foundation

struct RevisionItem: Equatable {
    enum Kind: String, Equatable {
        case fact
        case task
    }

    let id: Int
    let kind: Kind
    var text: String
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
            switch edit {
            case .add(let kind, let text):
                let text = try Self.itemText(text)
                if draft.items.contains(where: { $0.kind == kind && $0.text == text }) { continue }
                draft.items.append(RevisionItem(id: draft.nextID, kind: kind, text: text))
                draft.nextID += 1
            case .update(let id, let text):
                let index = try draft.indexForEdit(id, before: nextID, editedIDs: &editedIDs)
                draft.items[index].text = try Self.itemText(text)
            case .remove(let id):
                let index = try draft.indexForEdit(id, before: nextID, editedIDs: &editedIDs)
                draft.items.remove(at: index)
            }
        }
        return draft
    }

    var modelInput: String {
        items.map { "\($0.id) [\($0.kind.rawValue)]: \($0.text)" }.joined(separator: "\n")
    }

    func renderBuiltIn(_ format: CaptureFormat) -> String {
        switch format {
        case .bullets, .custom:
            return items.map { "• \($0.text)" }.joined(separator: "\n")
        case .prose:
            return items.map { item in
                guard let last = item.text.last, !".?!".contains(last) else { return item.text }
                return item.text + "."
            }.joined(separator: " ")
        case .outline:
            return [
                section("Notes", kind: .fact, prefix: "  • "),
                section("Action items", kind: .task, prefix: "  • "),
            ].compactMap { $0 }.joined(separator: "\n\n")
        case .tasks:
            return [
                section("Action items", kind: .task, prefix: "[ ] "),
                section("Notes", kind: .fact, prefix: "• "),
            ].compactMap { $0 }.joined(separator: "\n\n")
        }
    }

    private func section(_ title: String, kind: RevisionItem.Kind, prefix: String) -> String? {
        let lines = items.filter { $0.kind == kind }.map { prefix + $0.text }
        return lines.isEmpty ? nil : ([title] + lines).joined(separator: "\n")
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
}
