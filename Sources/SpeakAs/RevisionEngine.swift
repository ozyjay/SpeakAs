import Foundation
import FoundationModels

@Generable
struct DictatedPoint {
    @Generable
    enum Category {
        case note
        case action
    }

    @Guide(description: "An action is an explicit assignment or to-do.")
    var category: Category

    @Guide(description: "A complete standalone point with all the details that belong to it.")
    var text: String

    var edit: RevisionEdit {
        let isAssignment = text.range(
            of: #"^(?:[Aa]sk\b|[Aa]ction item\b|[\p{Lu}][\p{L}'’-]*(?: [\p{Lu}][\p{L}'’-]*)? should\b)"#,
            options: .regularExpression
        ) != nil
        let isPolicyOrPlan = text.range(
            of: #"(?i)^(?:we(?:'ll|’ll| will)\b|[^,.;:]+\b(?:remains?|must be)\b)"#,
            options: .regularExpression
        ) != nil
        return .add(isAssignment || (category == .action && !isPolicyOrPlan) ? .task : .fact, text)
    }
}

@Generable
struct ExtractedDictation {
    var points: [DictatedPoint]
}

@Generable
struct AssignedPoints {
    var numbers: [Int]
}

@Generable
struct ItemCorrection {
    @Guide(description: "The existing item number.")
    var id: Int
    @Guide(description: "A short exact quote of the words in the existing item to replace.")
    var oldWords: String
    @Guide(description: "The new words that fit in the same place.")
    var newWords: String
}

@Generable
struct ItemRemoval {
    var id: Int
    @Guide(description: "An exact quote of the removal request from the user's dictation.")
    var request: String

    func validated(for phrase: String) throws -> RevisionEdit {
        let evidence = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !evidence.isEmpty, phrase.localizedCaseInsensitiveContains(evidence) else {
            throw RevisionError.invalidEdit
        }
        return .remove(id: id)
    }
}

@Generable
struct DocumentChanges {
    var corrections: [ItemCorrection]
    var removals: [ItemRemoval]
    var newPoints: [DictatedPoint]
}

enum RevisionEngine {
    private static let pointInstructions = """
    Write one complete note per independent decision or requirement, and one action per assignment.
    Carry over every stated condition, exception, reason, owner, quantity and deadline, even when said later.
    Example: "Nico should call the vendor by noon. Call only after the invoice arrives. The shop opens at ten."
    yields action "Nico should call the vendor by noon, after the invoice arrives" and note "The shop opens at ten".
    Skip filler. Use only what the speaker said and drop values they immediately correct.
    """

    private static let correctionInstructions = """
    Apply the dictation to the numbered document. List only changes. Skip filler and restated points.
    Correct an item by replacing exact words from it with the new words. Keep the old span short.
    For example, change "Friday" to "Monday" when the speaker moves a deadline, leaving the rest of the item alone.
    For an ownership transfer replace the old owner's name with the new owner's name.
    For a removal, cite the exact words of the explicit request. Leave an empty array for each kind with no changes.
    List only genuinely new points separately. Resolve references such as "it" to the name of the thing described.
    """

    static func revise(
        _ previous: RevisionSnapshot,
        with phrase: String,
        presentation: RevisionPresentation
    ) async throws -> RevisionSnapshot {
        let model = SystemLanguageModel.default
        guard case .available = model.availability else { throw RevisionError.modelUnavailable }
        let edits = try await proposeEdits(to: previous.document, phrase: phrase, model: model)
        let document = try previous.document.applying(edits)
        if document == previous.document, presentation == previous.presentation { return previous }

        try Task.checkCancellation()
        let output = try await render(document, presentation: presentation, model: model)
        return RevisionSnapshot(document: document, presentation: presentation, output: output)
    }

    private static func proposeEdits(
        to document: RevisionDocument, phrase: String, model: SystemLanguageModel
    ) async throws -> [RevisionEdit] {
        let transcript = phrase.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #if compiler(>=6.4)
        let options = GenerationOptions(samplingMode: .greedy)
        #else
        let options = GenerationOptions(sampling: .greedy)
        #endif
        if document.items.isEmpty {
            let segments = DictationSegments(transcript)
            if segments.sentences.count >= 3, segments.isEnglish {
                let points = segments.completePoints
                guard !points.isEmpty else { return [] }
                let classifier = LanguageModelSession(model: model, instructions: """
                Identify explicit assignments in the numbered notes. An assignment gives a person or team
                a specific task, or explicitly asks someone to do it. Schedules, decisions, contingencies
                and general requirements are notes. Return only the numbers of the assignments.
                """)
                let draft = try await classifier.respond(
                    to: numbered(points), generating: AssignedPoints.self, options: options
                ).content
                let assignments = Set(draft.numbers)
                return points.enumerated().map { offset, text in
                    DictatedPoint(category: assignments.contains(offset + 1) ? .action : .note, text: text).edit
                }
            }
            let session = LanguageModelSession(model: model, instructions: pointInstructions)
            let draft = try await session.respond(
                to: "Extract all the points from this dictation:\n\(transcript)",
                generating: ExtractedDictation.self, options: options
            ).content
            return draft.points.map(\.edit)
        }

        let session = LanguageModelSession(model: model, instructions: correctionInstructions + "\n" + pointInstructions)
        let response = try await session.respond(
            to: "Current items:\n\(document.modelInput)\n\nDictation:\n\(transcript)",
            generating: DocumentChanges.self, options: options
        ).content
        let evidence = RevisionEvidence(transcript)
        let removals = response.removals.compactMap { removal -> RevisionEdit? in
            guard let item = document.items.first(where: { $0.id == removal.id }),
                  evidence.supportsRemoval(removal.request, of: item, among: document.items) else { return nil }
            return try? removal.validated(for: transcript)
        }
        let removedIDs = Set(removals.compactMap { edit -> Int? in
            guard case let .remove(id) = edit else { return nil }
            return id
        })
        let corrections = response.corrections.compactMap { change -> RevisionEdit? in
            guard !removedIDs.contains(change.id),
                  let item = document.items.first(where: { $0.id == change.id }),
                  let edit = try? correction(change, in: document),
                  case let .update(_, revised) = edit,
                  evidence.supportsCorrection(from: item.text, to: revised) else { return nil }
            return edit
        }

        let afterCorrections = try document.applying(removals + corrections)
        var knownTexts = (document.items + afterCorrections.items).map(\.text)
        var additions: [RevisionEdit] = []
        for point in response.newPoints where evidence.supportsAddition(point.text, alongside: knownTexts) {
            additions.append(point.edit)
            knownTexts.append(point.text)
        }
        return removals + corrections + additions
    }

    private static func numbered(_ lines: [String]) -> String {
        lines.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
    }

    static func correction(_ correction: ItemCorrection, in document: RevisionDocument) throws -> RevisionEdit {
        guard let item = document.items.first(where: { $0.id == correction.id }) else {
            throw RevisionError.invalidTarget(correction.id)
        }
        let old = correction.oldWords.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !old.isEmpty, let range = item.text.range(of: old, options: .literal) else {
            throw RevisionError.invalidEdit
        }
        let afterStart = item.text.index(after: range.lowerBound)
        guard item.text.range(of: old, options: .literal, range: afterStart..<item.text.endIndex) == nil else {
            throw RevisionError.invalidEdit
        }
        return .update(id: item.id, text: item.text.replacingCharacters(in: range, with: correction.newWords))
    }

    private static func render(
        _ document: RevisionDocument,
        presentation: RevisionPresentation,
        model: SystemLanguageModel
    ) async throws -> String {
        guard !document.items.isEmpty else { return "" }
        guard presentation.format == .custom else { return document.renderBuiltIn(presentation.format) }

        let session = LanguageModelSession(model: model, instructions: """
        Format the stored items according to the layout requested by the user. Preserve their facts,
        wording where practical, task owners and deadlines. Return only the formatted document.
        """)
        let prompt = """
        Custom layout:
        \(presentation.custom)

        Stored items (IDs are for reference only):
        \(document.modelInput)
        """
        let response = try await session.respond(to: prompt)
        let output = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !output.isEmpty else { throw RevisionError.emptyCustomOutput }
        return output
    }
}
