import Foundation
import Testing
@testable import SpeakAs

@Suite(.serialized, .enabled(
    if: ProcessInfo.processInfo.environment["SPEAKAS_TEST_MODEL"] == "1",
    "Set SPEAKAS_TEST_MODEL=1 to run the local typed dictation scenarios."
))
struct ComplexTypedRevisionIntegrationTests {
    @Test(arguments: TypedDictationScenario.all + TypedDictationScenario.expanded)
    func revisesDictation(_ scenario: TypedDictationScenario) async throws {
        let presentation = try #require(RevisionPresentation(format: scenario.format))
        let document = try RevisionDocument().applying(scenario.seed)
        var snapshot = RevisionSnapshot(
            document: document, presentation: presentation, output: document.renderBuiltIn(scenario.format)
        )

        for (index, turn) in scenario.turns.enumerated() {
            let previous = snapshot
            let context = "\(scenario.name), turn \(index + 1): \(turn.phrase)"
            do {
                snapshot = try await RevisionEngine.revise(previous, with: turn.phrase, presentation: presentation)
            } catch {
                Issue.record("Model request failed for \(context): \(String(reflecting: error))")
                return
            }

            let before = previous.document.items
            let after = snapshot.document.items
            let result = "\(context)\n\(snapshot.output)"
            var changedIDs = Set<Int>()
            var added = after.filter { item in !before.contains { $0.id == item.id } }
            for change in turn.changes {
                switch change {
                case let .addition(kind, required, excluded):
                    let match = try #require(added.firstIndex {
                        (kind == nil || $0.kind == kind) && Self.contains(required, in: $0.text)
                    }, "Expected a new \(kind?.rawValue ?? "item") with \(required) in one item. \(result)")
                    for term in excluded {
                        #expect(!Self.contains([term], in: added[match].text), "Found unwanted detail \(term). \(result)")
                    }
                    added.remove(at: match)
                case let .update(anchor, required, excluded):
                    let matches = before.filter { Self.contains([anchor], in: $0.text) }
                    try #require(matches.count == 1, "Expected one existing item for \(anchor). \(result)")
                    let original = matches[0]
                    changedIDs.insert(original.id)
                    let updated = try #require(after.first { $0.id == original.id }, "Missing original ID for \(anchor). \(result)")
                    #expect(updated.kind == original.kind, Comment(rawValue: result))
                    #expect(Self.contains(required, in: updated.text), "Expected \(required) in the updated item. \(result)")
                    for term in excluded {
                        #expect(!Self.contains([term], in: updated.text), "Found superseded detail \(term). \(result)")
                    }
                case let .remove(anchor):
                    let matches = before.filter { Self.contains([anchor], in: $0.text) }
                    try #require(matches.count == 1, "Expected one existing item for \(anchor). \(result)")
                    let original = matches[0]
                    changedIDs.insert(original.id)
                    #expect(!after.contains { $0.id == original.id }, "Expected removal of \(anchor). \(result)")
                }
            }
            #expect(added.isEmpty, "Unexpected new items: \(added.map(\.text)). \(result)")
            for original in before where !changedIDs.contains(original.id) {
                #expect(after.contains(original), "Changed an unrelated item: \(original.text). \(result)")
            }
            #expect(snapshot.output == snapshot.document.renderBuiltIn(scenario.format), Comment(rawValue: result))
        }
    }

    // Terms separated by | allow equivalent wording without fixing the model's sentence structure.
    private static func contains(_ required: [String], in text: String) -> Bool {
        let words = " " + normalised(text) + " "
        return required.allSatisfy { term in
            term.split(separator: "|").contains { words.contains(" " + normalised(String($0)) + " ") }
        }
    }

    private static func normalised(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_AU"))
            .split { !$0.isLetter && !$0.isNumber }
            .joined(separator: " ")
    }
}

struct TypedDictationScenario: CustomTestStringConvertible {
    enum Change {
        case addition(RevisionItem.Kind?, [String], [String])
        case update(String, requires: [String], excludes: [String] = [])
        case remove(String)

        static func add(_ kind: RevisionItem.Kind?, _ required: String..., excludes: [String] = []) -> Self {
            .addition(kind, required, excludes)
        }
    }

    struct Turn {
        let phrase: String
        let changes: [Change]

        init(_ phrase: String, _ changes: Change...) {
            self.phrase = phrase
            self.changes = changes
        }
    }

    let name: String
    let seed: [RevisionEdit]
    let format: CaptureFormat
    let turns: [Turn]

    var testDescription: String { name }

    init(_ name: String, seed: [RevisionEdit] = [], format: CaptureFormat = .bullets, _ turns: Turn...) {
        self.name = name
        self.seed = seed
        self.format = format
        self.turns = turns
    }
}
