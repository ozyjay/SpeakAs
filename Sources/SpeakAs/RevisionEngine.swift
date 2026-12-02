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

    var isExplicitAssignment: Bool {
        text.range(
            of: #"^(?:[Aa]sk\b|[Aa]ction item\b|[\p{Lu}][\p{L}'’-]*(?: [\p{Lu}][\p{L}'’-]*)? should\b)"#,
            options: .regularExpression
        ) != nil
    }

    var edit: RevisionEdit {
        let isPolicyOrPlan = text.range(
            of: #"(?i)^(?:we(?:'ll|’ll| will)\b|[^,.;:]+\b(?:remains?|must be)\b)"#,
            options: .regularExpression
        ) != nil
        return .add(isExplicitAssignment || (category == .action && !isPolicyOrPlan) ? .task : .fact, text)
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

    func completingDaypart(in transcript: String, document: RevisionDocument) -> Self {
        let weekday = #/(?:Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday)/#
        let clock = #/[0-9]{1,2}(?::[0-9]{2})? ?(?:am|pm)/#
        let stated = transcript.matches(of: #/\b((?:Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday)) (?:morning|afternoon|evening|night)\b/#.ignoresCase())
        guard stated.count == 1, let daypart = stated.first,
              transcript.firstMatch(of: clock.ignoresCase()) == nil,
              transcript.firstMatch(of: #/\b(?:same (?:start )?time|keep (?:the |its )?(?:start )?time)\b/#.ignoresCase()) == nil,
              let item = document.items.first(where: { $0.id == id }),
              let oldDay = oldWords.firstMatch(of: weekday.ignoresCase()),
              let newDay = newWords.firstMatch(of: weekday.ignoresCase()),
              newDay.0.caseInsensitiveCompare(daypart.1) == .orderedSame,
              let oldRange = item.text.range(of: oldWords, options: .literal)
        else { return self }

        let weekdayPattern = #"(?:Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday)"#
        let clockPattern = #"[0-9]{1,2}(?::[0-9]{2})? ?(?:am|pm)"#
        let deadlinePattern = "\\b(?:\(clockPattern) \(weekdayPattern)|\(weekdayPattern)(?: at)? \(clockPattern))\\b"
        guard let timedDeadline = try? Regex(deadlinePattern).ignoresCase() else { return self }
        let oldDeadline = item.text.matches(of: timedDeadline)
            .filter { $0.range.overlaps(oldRange) && item.text[$0.range].localizedCaseInsensitiveContains(oldDay.0) }
        guard oldDeadline.count == 1, let deadline = oldDeadline.first else { return self }

        var completed = self
        let expandedStart = min(oldRange.lowerBound, deadline.range.lowerBound)
        let expandedEnd = max(oldRange.upperBound, deadline.range.upperBound)
        completed.oldWords = String(item.text[expandedStart..<expandedEnd])
        let completeDaypart = newWords.range(
            of: daypart.0, options: .caseInsensitive, range: newDay.range.lowerBound..<newWords.endIndex
        )
        let dayRange = completeDaypart ?? newDay.range
        let suppliedClock = newWords.matches(of: timedDeadline).first { $0.range.overlaps(dayRange) }?.range
        let start = min(dayRange.lowerBound, suppliedClock?.lowerBound ?? dayRange.lowerBound)
        let end = max(dayRange.upperBound, suppliedClock?.upperBound ?? dayRange.upperBound)
        completed.newWords = newWords.replacingCharacters(in: start..<end, with: daypart.0)
        return completed
    }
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
        presentation: RevisionPresentation,
        useRecentEdit: Bool = true
    ) async throws -> RevisionSnapshot {
        let editablePhrase = RevisionEvidence.removingInformationalQuestions(from: phrase)
        guard !editablePhrase.isEmpty else { return previous }
        let model = SystemLanguageModel.default
        guard case .available = model.availability else { throw RevisionError.modelUnavailable }
        let commands = useRecentEdit && previous.recentEdit != nil
            ? RecentRevisionEdit.commands(in: editablePhrase) : [editablePhrase]
        var draft = previous
        for command in commands {
            try Task.checkCancellation()
            let edits = try await proposeEdits(to: draft, phrase: command, model: model, useRecentEdit: useRecentEdit)
            draft.document = try draft.document.applying(edits)
        }
        let document = draft.document
        if document == previous.document, presentation == previous.presentation { return previous }

        try Task.checkCancellation()
        let output = try await render(document, presentation: presentation, model: model)
        let recentEdit = document == previous.document ? previous.recentEdit : RecentRevisionEdit(
            phrase: editablePhrase, before: previous.document, after: document
        )
        return RevisionSnapshot(document: document, presentation: presentation, output: output, recentEdit: recentEdit)
    }

    private static func proposeEdits(
        to previous: RevisionSnapshot, phrase: String, model: SystemLanguageModel, useRecentEdit: Bool
    ) async throws -> [RevisionEdit] {
        let document = previous.document
        let transcript = phrase.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if let observations = RevisionEvidence.standaloneObservations(in: transcript) {
            return observations.map { .add(.fact, $0) }
        }
        if RevisionEvidence.repeatsSingleWord(transcript, in: document) { return [] }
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
            return joinedPoints(draft.points, segments: segments).map(\.edit)
        }

        let focusedIDs = useRecentEdit && RecentRevisionEdit.isStandaloneReference(transcript)
            ? (previous.recentEdit?.liveItemIDs(in: document) ?? []) : []
        // A bare reference gives the model no authority to choose between multiple recent edits.
        if focusedIDs.count > 1 { return [] }
        let focusedID = focusedIDs.first
        let session = LanguageModelSession(model: model, instructions: correctionInstructions + "\n" + pointInstructions)
        let response = try await session.respond(
            to: followUpPrompt(previous, transcript: transcript, useRecentEdit: useRecentEdit),
            generating: DocumentChanges.self, options: options
        ).content
        let evidence = RevisionEvidence(transcript)
        let removals = response.removals.compactMap { removal -> RevisionEdit? in
            guard focusedID == nil || removal.id == focusedID,
                  let item = document.items.first(where: { $0.id == removal.id }),
                  evidence.supportsRemoval(removal.request, of: item, among: document.items) else { return nil }
            return try? removal.validated(for: transcript)
        }
        let removedIDs = Set(removals.compactMap { edit -> Int? in
            guard case let .remove(id) = edit else { return nil }
            return id
        })
        let explicitGroups = Dictionary(grouping: evidence.explicitReplacements(in: document.items), by: \.id)
        let explicit = document.items.compactMap { item -> ItemCorrection? in
            guard let matches = explicitGroups[item.id], matches.count == 1 else { return nil }
            return matches.first
        }
        let explicitIDs = Set(explicit.map(\.id))
        var appliedChanges: [ItemCorrection] = []
        var recoveredPurchases: [DictatedPoint] = []
        let proposedChanges = explicit + response.corrections.filter { !explicitIDs.contains($0.id) }
        let corrections = proposedChanges.compactMap { proposed -> RevisionEdit? in
            guard focusedID == nil || proposed.id == focusedID,
                  !removedIDs.contains(proposed.id),
                  let item = document.items.first(where: { $0.id == proposed.id }) else { return nil }
            let timedChange = proposed.completingDaypart(in: transcript, document: document)
            let change = evidence.narrowingQuantityCorrection(timedChange, in: item)
            guard let edit = try? correction(change, in: document),
                  case let .update(_, revised) = edit else { return nil }
            guard evidence.supportsCorrection(from: item.text, to: revised) else {
                if let purchase = evidence.standalonePurchase(matching: revised) {
                    recoveredPurchases.append(DictatedPoint(category: .action, text: purchase))
                }
                return nil
            }
            appliedChanges.append(change)
            return edit
        }

        let afterCorrections = try document.applying(removals + corrections)
        if focusedID != nil { return removals + corrections }
        var knownTexts = (document.items + afterCorrections.items).map(\.text)
        var additions: [RevisionEdit] = []
        for var point in response.newPoints + recoveredPurchases
        where evidence.supportsAddition(point.text, alongside: knownTexts) {
            guard !appliedChanges.contains(where: {
                explicitIDs.contains($0.id) && evidence.isReplacementEcho(point.text, of: $0)
            }) else { continue }
            guard !appliedChanges.contains(where: {
                evidence.repeatsHandover(point.text, change: $0, in: document) ||
                    evidence.repeatsDeadline(point.text, change: $0, in: afterCorrections) ||
                    evidence.repeatsQuantityCorrection(point.text, change: $0, in: afterCorrections)
            })
            else { continue }
            point.text = evidence.resolvingSubject(in: point.text, against: afterCorrections.items)
            additions.append(point.edit)
            knownTexts.append(point.text)
        }
        return removals + corrections + additions
    }

    static func followUpPrompt(_ snapshot: RevisionSnapshot, transcript: String, useRecentEdit: Bool) -> String {
        var prompt = "Current items:\n\(snapshot.document.modelInput)\n\n"
        if useRecentEdit, RecentRevisionEdit.refersBack(transcript), let recent = snapshot.recentEdit {
            let ids = recent.liveItemIDs(in: snapshot.document)
            if !ids.isEmpty {
                prompt += """
                Most recent document edit:
                Previous dictation excerpt: \(String(reflecting: recent.phrase))
                Existing items changed in that edit: \(ids.map(String.init).joined(separator: ", "))
                Use this only to resolve a reference in the new dictation. An explicitly named target takes priority.
                For a correction, replace the smallest exact span. Preserve quantities, dates, owners and other details
                the speaker did not change. A correction is an update to the item, with no new point for the same request.


                """
            }
        }
        return prompt + "Dictation:\n\(transcript)"
    }

    private static func joinedPoints(_ draft: [DictatedPoint], segments: DictationSegments) -> [DictatedPoint] {
        guard segments.isEnglish else { return draft }
        var joined: [DictatedPoint] = []
        for point in draft {
            if let previous = joined.last, !point.isExplicitAssignment,
               DictationSegments.isContinuation(point.text, of: previous.text) {
                let last = joined.count - 1
                let separator = previous.text.last.map { ".!?".contains($0) } == true ? " " : ". "
                joined[last].text += separator + point.text
                if !previous.isExplicitAssignment, DictationSegments.procurementQuantity(in: previous.text) != nil {
                    joined[last].category = .note
                }
            } else {
                joined.append(point)
            }
        }
        return joined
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
