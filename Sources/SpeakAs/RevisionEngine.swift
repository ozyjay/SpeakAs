import Foundation
import FoundationModels

@Generable
enum ProposedOperation {
    case addFact
    case addTask
    case update
    case remove
}

@Generable
struct ProposedEdit {
    var operation: ProposedOperation
    @Guide(description: "Existing item ID for update or remove. Use 0 when adding.")
    var itemID: Int
    @Guide(description: "One complete, standalone fact or task, with its related details. For update, copy the existing text and change only what the speaker corrected. For remove, quote the words requesting removal.")
    var text: String

    func validated(for phrase: String) throws -> RevisionEdit {
        switch operation {
        case .addFact:
            return .add(.fact, text)
        case .addTask:
            return .add(.task, text)
        case .update:
            return .update(id: itemID, text: text)
        case .remove:
            let evidence = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !evidence.isEmpty, phrase.localizedCaseInsensitiveContains(evidence) else {
                throw RevisionError.invalidEdit
            }
            return .remove(id: itemID)
        }
    }
}

@Generable
struct ProposedEdits {
    @Guide(description: "Only edits for the new phrase, one complete decision, requirement, or task per edit.")
    var edits: [ProposedEdit]
}

enum RevisionEngine {
    private static let editingInstructions = """
    Convert the new phrase into edits. Separate independent decisions, requirements, and tasks into individual
    edits, even when dictated in the same sentence. Each edit's text will be shown directly to the user.
    Write out the full point with its stated owner, deadline, quantities, conditions, exceptions, and reasons.
    Attach supporting details to the point they describe, including details given in a later sentence.
    Omit filler and keep the original meaning and tense.
    """

    private static let additionInstructions = """
    The document is empty. Use only addFact and addTask.

    Example phrase:
    "Open the shop at nine, use red signage, and ask Sam to print 50 flyers by Friday. Sam needs Jo's approval before printing."
    Example edits:
    addFact (0): Open the shop at nine
    addFact (0): Use red signage
    addTask (0): Ask Sam to print 50 flyers by Friday after Jo approves them
    """

    private static let revisionInstructions = """
    Use addFact and addTask for new points. Update the existing ID for a correction.
    Use the existing item's wording and change only the part the
    speaker corrected. Keep the other details and omit old values and correction wording. Leave restated and
    unmentioned items alone. Remove only when explicitly requested and quote that request in the removal edit.

    Example existing items: 1 "Open the shop at nine", 2 "Use red signage",
    3 "Offer free delivery within five kilometres on orders over $80".
    Example phrase: "Open the shop at nine as planned, but make the delivery minimum $100 and use yellow instead of red."
    Example edits:
    update (3): Offer free delivery within five kilometres on orders over $100
    update (2): Use yellow signage
    """

    static func revise(
        _ previous: RevisionSnapshot,
        with phrase: String,
        presentation: RevisionPresentation
    ) async throws -> RevisionSnapshot {
        let model = SystemLanguageModel.default
        guard case .available = model.availability else { throw RevisionError.modelUnavailable }
        let isEmpty = previous.document.items.isEmpty
        let instructions = isEmpty ? additionInstructions : revisionInstructions
        let session = LanguageModelSession(model: model, instructions: editingInstructions + "\n\n" + instructions)
        let prompt = """
        Existing items (ID, kind, text):
        \(isEmpty ? "(none)" : previous.document.modelInput)

        New phrase:
        \(phrase)

        Return one edit per independent point that changes the document. Keep all details stated for that point.
        Use only the actual phrase and existing items. Return an empty list if nothing changes.
        """
        let proposal = try await session.respond(
            to: prompt, generating: ProposedEdits.self, options: GenerationOptions(temperature: 0.1)
        ).content
        let edits = try proposal.edits.map { try $0.validated(for: phrase) }
        let document = try previous.document.applying(edits)
        if document == previous.document, presentation == previous.presentation { return previous }

        try Task.checkCancellation()
        let output = try await render(document, presentation: presentation, model: model)
        return RevisionSnapshot(document: document, presentation: presentation, output: output)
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
