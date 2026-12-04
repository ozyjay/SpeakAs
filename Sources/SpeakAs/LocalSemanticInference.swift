import Foundation
import FoundationModels

struct LocalSemanticInference: SemanticInference {
    func propose(_ request: SemanticRequest) async throws -> SemanticPlan {
        guard !request.fresh.isEmpty else { return SemanticPlan(stamp: request.stamp, actions: []) }
        let sentences = request.fresh.flatMap { source in
            RevisionEvidence.sentences(in: source.text).map { Quote(source: source, text: $0) }
        }
        if !sentences.isEmpty, sentences.allSatisfy({ RevisionEvidence($0.text).hasExplicitRemoval }),
           !request.fresh.flatMap(Self.excerpts).contains(where: { RevisionEvidence.startsExplicitAddition($0.text) }) {
            let items = request.candidates.map { RevisionItem(id: $0.id, kind: .fact, text: $0.text) }
            let actions = sentences.map { quote -> SemanticAction in
                let evidence = RevisionEvidence(quote.text)
                let target = RevisionEvidence.isUnconditionalRemoval(quote.text)
                    ? items.first { evidence.supportsRemoval(quote.text, of: $0, among: items) } : nil
                return SemanticAction(kind: target == nil ? .deferInput : .retract, sourceID: quote.source.id,
                                      quote: quote.text, target: target?.id)
            }
            return SemanticPlan(stamp: request.stamp, actions: actions)
        }
        let model = SystemLanguageModel.default
        guard case .available = model.availability else { throw RevisionError.modelUnavailable }
        #if compiler(>=6.4)
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: SemanticRequest.outputTokens)
        #else
        let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: SemanticRequest.outputTokens)
        #endif
        do {
            let actions: [SemanticAction]
            if request.additionsOnly {
                let points = Self.openingPoints(request.fresh)
                let opening = LanguageModelSession(model: model, instructions: """
                Identify explicit assignments and to-dos in the numbered notes. Schedules, shared \
                plans, decisions, policies, contingencies and observations are notes. Return only \
                the numbers of the assignments or practical to-dos.
                """)
                let numbered = points.enumerated().map { "\($0.offset + 1): \($0.element.text)" }.joined(separator: "\n")
                let response = try await opening.respond(
                    to: numbered, generating: AssignedPoints.self, options: options
                )
                let assignments = Set(response.content.numbers)
                actions = try Self.bind(
                    DocumentChanges(corrections: [], removals: [], newPoints: points.enumerated().map { offset, point in
                        let actionable = RevisionEvidence(point.text).hasActionRequest
                        return DictatedPoint(category: assignments.contains(offset + 1) && actionable ? .action : .note,
                                             text: point.text)
                    }),
                    to: request
                )
            } else {
                let session = LanguageModelSession(model: model, instructions: """
                \(RevisionEngine.correctionInstructions)
                \(RevisionEngine.pointInstructions)
                Use the latest dictation for every change. Earlier dictation is background only. \
                When a named detail qualifies an existing point, replace the smallest span. A different \
                observation about the same topic is a new point. Skip ambiguous corrections. \
                Keep the speaker's words in new points. Supply only the changes, with no placeholders.
                """)
                let response = try await session.respond(
                    to: Self.prompt(request), generating: DocumentChanges.self, options: options
                )
                actions = try Self.bind(response.content, to: request)
            }
            return SemanticPlan(stamp: request.stamp, actions: actions)
        } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
            throw SemanticError.contextOverflow
        }
    }

    private static func prompt(_ request: SemanticRequest) -> String {
        var sections = ["Current document:\n\(request.candidates.map(\.description).joined(separator: "\n"))"]
        if !request.context.isEmpty {
            let background = request.context.map { $0.text.debugDescription }.joined(separator: "\n")
            sections.append("Earlier dictation for reference only:\n\(background)")
        }
        if !request.reconsidered.isEmpty {
            sections.append("Earlier unresolved text that the latest dictation may clarify:\n\(lines(request.reconsidered))")
        }
        sections.append("Latest dictation:\n\(lines(request.fresh))")
        return sections.joined(separator: "\n\n")
    }

    private static func lines(_ inputs: [RevisionSource]) -> String {
        inputs.map { "\($0.id): \($0.text.debugDescription)" }.joined(separator: "\n")
    }

    private struct Quote {
        let source: RevisionSource
        let text: String
    }

    private static func openingPoints(_ sources: [RevisionSource]) -> [Quote] {
        sources.flatMap { source in
            DictationSegments(source.text).completePoints.flatMap { point in
                let separator = #/,\s+(?=(?:and\s+)?(?:use|add|include|ask|assign|make sure)\b)/#.ignoresCase()
                return point.split(separator: separator).compactMap { part -> Quote? in
                    let text = part.replacingOccurrences(
                        of: #"(?i)^(?:(?:one more thing)[,\s]+|let['’]s |and (?:make sure we )?)"#,
                        with: "", options: .regularExpression
                    ).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty, text.caseInsensitiveCompare("one more thing") != .orderedSame else { return nil }
                    return Quote(source: source, text: text.prefix(1).uppercased() + text.dropFirst())
                }
            }
        }
    }

    private static func excerpts(_ source: RevisionSource) -> [Quote] {
        let sentences = RevisionEvidence.sentences(in: source.text)
        let clauses = sentences.flatMap { sentence in
            sentence.components(separatedBy: ", ").flatMap { part -> [String] in
                guard let boundary = part.firstMatch(
                    of: #/\s+and\s+(?=(?:use|add|remove|ask|include|change|move|replace)\b)/#.ignoresCase()
                ) else { return [part] }
                return [String(part[..<boundary.range.lowerBound]), String(part[boundary.range.upperBound...])]
            }
        }
        return (clauses + sentences + [source.text]).map { Quote(source: source, text: $0) }
    }

    private static func bind(_ response: DocumentChanges, to request: SemanticRequest) throws -> [SemanticAction] {
        let candidates = Dictionary(uniqueKeysWithValues: request.candidates.map { ($0.id, $0) })
        let items = request.candidates.map { RevisionItem(id: $0.id, kind: .fact, text: $0.text) }
        let fresh = request.fresh.flatMap(excerpts)
        let cited = fresh + request.reconsidered.flatMap(excerpts)
        var corrections: [Int: SemanticAction] = [:]
        for quote in fresh {
            for change in RevisionEvidence(quote.text).explicitReplacements(in: items) where corrections[change.id] == nil {
                corrections[change.id] = revision(change, quote: quote)
            }
        }
        for change in response.corrections where corrections[change.id] == nil {
            guard !change.oldWords.isEmpty, !change.newWords.isEmpty else { continue }
            guard let item = candidates[change.id],
                  let range = item.text.range(of: change.oldWords, options: .literal) else {
                throw RevisionError.invalidEdit
            }
            let updated = item.text.replacingCharacters(in: range, with: change.newWords)
            guard let quote = cited.first(where: { candidate in
                RevisionEvidence(candidate.text).supportsCorrection(
                    from: item.text, to: updated, hasReferenceTarget: true,
                    allowsWeekdayFragment: true, allowsShortChoice: true
                )
            }) else { throw RevisionError.invalidEdit }
            corrections[change.id] = revision(change, quote: quote)
        }
        let removals = try response.removals.compactMap { removal -> SemanticAction? in
            let words = removal.request.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { return nil }
            guard let quote = cited.first(where: { $0.text.localizedCaseInsensitiveContains(words) }) else {
                throw RevisionError.invalidEdit
            }
            return SemanticAction(kind: .retract, sourceID: quote.source.id, quote: words, target: removal.id)
        }
        let changes = corrections.values.sorted { ($0.sourceID, $0.target ?? 0) < ($1.sourceID, $1.target ?? 0) } + removals
        var grouped = Set(changes.compactMap(\.target))
        var associations: [SemanticAction] = []
        let directlyAdded = openingPoints(request.fresh).compactMap { point -> DictatedPoint? in
            guard !request.additionsOnly, RevisionEvidence.startsExplicitAddition(point.text) else { return nil }
            let directive = point.text.firstMatch(of: #/^(?:add|include)\s+(.+)$/#.ignoresCase())
            return DictatedPoint(category: .note, text: directive.map { String($0.1) } ?? point.text)
        }
        var added = Set<String>()
        let additions = try (directlyAdded + response.newPoints).compactMap { point -> SemanticAction? in
            let text = point.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let key = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
            guard added.insert(key).inserted else { return nil }
            guard let quote = fresh.first(where: { SemanticSession.groundedAddition(text, quote: $0.text) }) else {
                throw RevisionError.invalidEdit
            }
            if changes.contains(where: {
                $0.sourceID == quote.source.id &&
                ($0.quote.localizedCaseInsensitiveContains(quote.text) || quote.text.localizedCaseInsensitiveContains($0.quote))
            }) { return nil }
            var topic = request.candidates.compactMap(\.group).first {
                quote.text.localizedCaseInsensitiveContains($0) && text.localizedCaseInsensitiveContains($0)
            }
            if topic == nil, let association = sharedTopic(for: text, quote: quote.text, items: items),
               grouped.insert(association.id).inserted {
                topic = association.label
                associations.append(SemanticAction(kind: .group, sourceID: quote.source.id, quote: quote.text,
                                                    target: association.id, group: association.label))
            }
            guard case let .add(kind, _) = point.edit else { return nil }
            return SemanticAction(kind: kind == .task ? .task : .note, sourceID: quote.source.id,
                                  quote: quote.text, text: text, group: topic)
        }
        let deferred = request.fresh.compactMap { source -> SemanticAction? in
            let words = source.text
            let evidence = RevisionEvidence(words)
            let isEdit = RecentRevisionEdit.refersBack(words) || evidence.hasExplicitRemoval
            guard isEdit, (changes + additions).allSatisfy({ $0.sourceID != source.id }) else { return nil }
            return SemanticAction(kind: .deferInput, sourceID: source.id, quote: words)
        }
        return changes + additions + associations + deferred
    }

    private static func sharedTopic(for text: String, quote: String, items: [RevisionItem]) -> (id: Int, label: String)? {
        let matches = RevisionEvidence(quote).referenceMatches(in: items)
        guard matches.count == 1, let item = items.first(where: { $0.id == matches[0] }) else { return nil }
        let prefix = zip(item.text.split(separator: " "), text.split(separator: " "))
            .prefix { $0.0.caseInsensitiveCompare($0.1) == .orderedSame }
            .map(\.0)
        let genericLead = ["the", "a", "an", "some", "buy", "get", "order", "purchase", "pick", "up", "add", "use"]
        let terms = prefix.drop(while: { genericLead.contains($0.lowercased()) })
        guard (2...4).contains(terms.count) else { return nil }
        let label = terms.joined(separator: " ")
        guard quote.localizedCaseInsensitiveContains(label) else { return nil }
        return (item.id, label)
    }

    private static func revision(_ change: ItemCorrection, quote: Quote) -> SemanticAction {
        SemanticAction(kind: .revise, sourceID: quote.source.id, quote: quote.text,
                       target: change.id, old: change.oldWords, text: change.newWords)
    }
}

struct SemanticRevision {
    let inference: any SemanticInference

    func revise(
        _ previous: RevisionSnapshot, session: SemanticSession, batch: [RevisionSource],
        presentation: RevisionPresentation
    ) async throws -> (snapshot: RevisionSnapshot, session: SemanticSession) {
        var request = try session.request(for: batch, in: previous)
        let plan: SemanticPlan
        let recentIDs = previous.recentEdit?.liveItemIDs(in: previous.document) ?? []
        if request.reconsidered.isEmpty, request.fresh.count == 1, let source = request.fresh.first,
           let change = RevisionEvidence.spokenItemCorrection(
               source.text, items: previous.document.items, recentIDs: recentIDs
           ) {
            let action = SemanticAction(kind: .revise, sourceID: source.id, quote: source.text,
                                        target: change.id, old: change.oldWords, text: change.newWords)
            plan = SemanticPlan(stamp: request.stamp, actions: [action])
        } else {
            do {
                plan = try await inference.propose(request)
            } catch SemanticError.contextOverflow {
                try Task.checkCancellation()
                request = request.trimmed
                plan = try await inference.propose(request)
            }
        }
        try Task.checkCancellation()
        var draft = session
        let document = try draft.applying(plan, request: request, batch: batch, to: previous)
        guard document != previous.document || (previous.presentation != presentation && !document.items.isEmpty)
        else { return (previous, draft) }
        let output = try await RevisionEngine.render(document, presentation: presentation, model: .default)
        try Task.checkCancellation()
        let recent = document == previous.document ? previous.recentEdit : RecentRevisionEdit(
            phrase: batch.map(\.text).joined(separator: " "), before: previous.document, after: document
        )
        return (RevisionSnapshot(document: document, presentation: presentation, output: output, recentEdit: recent), draft)
    }
}
