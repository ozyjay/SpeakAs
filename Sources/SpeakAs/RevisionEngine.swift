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
    @Guide(description: "One standalone fact or task. For update, state the resulting detail with no old value or correction language. For remove, quote the words requesting removal.")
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
    @Guide(description: "Only edits for the new phrase, one independent detail per edit.")
    var edits: [ProposedEdit]
}

enum RevisionEngine {
    private static let editingInstructions = """
    Convert each dictated phrase into a list of edits to a document. Process each independent detail separately.
    Text for one edit should contain only one decision, requirement, or task. Split combined sentences and lists.
    A task can include its stated owner and deadline. Preserve meaning and tense. Omit conversational filler.

    For an empty document and the phrase "Open the shop at nine, use red signage, and offer free delivery":
    addFact (0): Open the shop at nine
    addFact (0): Use red signage
    addFact (0): Offer free delivery

    For items 1 "Open the shop at nine", 2 "Use red signage", 3 "Offer free delivery",
    and the phrase "Actually open at ten, and use yellow instead of red. Ask Sam to print flyers by Friday":
    update (1): Open the shop at ten
    update (2): Use yellow signage
    addTask (0): Ask Sam to print flyers by Friday

    Existing items with no edit automatically stay as they are. For an update, keep the item's original wording
    and replace the changed detail. Store the resulting decision: "Use yellow signage", with no mention of red
    or phrases such as "instead of" or "change to". Skip repeated details. Remove an item only when the speaker
    clearly asks to drop it, and quote the removal request as evidence. Do not invent content.
    """

    static func revise(
        _ previous: RevisionSnapshot,
        with phrase: String,
        presentation: RevisionPresentation
    ) async throws -> RevisionSnapshot {
        let model = SystemLanguageModel.default
        guard case .available = model.availability else { throw RevisionError.modelUnavailable }
        let session = LanguageModelSession(model: model, instructions: editingInstructions)
        let prompt = """
        Existing items (ID, kind, text):
        \(previous.document.items.isEmpty ? "(none)" : previous.document.modelInput)

        New phrase:
        \(phrase)

        Propose only the edits. Split independent details. For updates, keep the existing item's context
        and replace the old value with the new one. Leave out superseded values and revision wording.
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
