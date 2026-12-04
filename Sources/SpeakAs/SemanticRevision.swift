import Foundation

struct RevisionSource: Equatable, Sendable {
    enum Origin: String, Sendable {
        case typed, finalSpeech, legacySegment
    }

    let id: Int
    let origin: Origin
    let text: String
}

struct SemanticStamp: Equatable, Sendable {
    let session: UUID
    let revision: Int
}

struct SemanticAction: Equatable, Sendable {
    enum Kind: String, Sendable {
        case note, task, revise, retract, group, deferInput
    }

    let kind: Kind
    let sourceID: Int
    let quote: String
    var target: Int?
    var old: String?
    var text: String?
    var group: String?
}

struct SemanticPlan: Sendable {
    let stamp: SemanticStamp
    let actions: [SemanticAction]
}

struct SemanticCandidate: Sendable {
    let id: Int
    let version: Int
    let description: String
    let text: String
    let group: String?
}

struct DeferredEvidence: Equatable, Sendable {
    let source: RevisionSource
    let targets: Set<Int>
    var reconsidered = false
}

struct SemanticRequest: Sendable {
    let stamp: SemanticStamp
    let fresh: [RevisionSource]
    let reconsidered: [RevisionSource]
    let context: [RevisionSource]
    let candidates: [SemanticCandidate]
    let essentialTargets: Set<Int>
    let additionsOnly: Bool

    static let inputBytes = 3_000
    static let maxActions = 24
    static let outputTokens = 1_200

    var trimmed: Self {
        Self(stamp: stamp, fresh: fresh, reconsidered: reconsidered, context: [],
             candidates: candidates.filter { essentialTargets.contains($0.id) }, essentialTargets: essentialTargets,
             additionsOnly: additionsOnly)
    }
}

protocol SemanticInference {
    func propose(_ request: SemanticRequest) async throws -> SemanticPlan
}

struct SemanticEdit {
    let edit: RevisionEdit?
    let target: Int?
    let group: String?
    let sourceID: Int
}

enum SemanticError: LocalizedError {
    case stale, contextOverflow

    var errorDescription: String? {
        switch self {
        case .stale: "The revision was superseded."
        case .contextOverflow: "The local model ran out of context. Copy pending input and submit shorter excerpts."
        }
    }
}

struct SemanticSession {
    private(set) var stamp = SemanticStamp(session: UUID(), revision: 0)
    private(set) var consumedThrough = 0
    private(set) var deferred: [DeferredEvidence] = []
    private var recent: [RevisionSource] = []

    mutating func advanceRevision() {
        stamp = SemanticStamp(session: stamp.session, revision: stamp.revision + 1)
    }

    func request(for batch: [RevisionSource], in snapshot: RevisionSnapshot) throws -> SemanticRequest {
        guard let first = batch.first, first.id > consumedThrough,
              zip(batch, batch.dropFirst()).allSatisfy({ $0.0.id < $0.1.id }) else {
            throw SemanticError.stale
        }
        let fresh = batch.compactMap { source -> RevisionSource? in
            let editable = RevisionEvidence.editableContent(in: source.text)
            guard !editable.isEmpty else { return nil }
            return RevisionSource(id: source.id, origin: source.origin, text: editable)
        }
        guard fresh.reduce(0, { $0 + $1.text.utf8.count }) <= SemanticRequest.inputBytes else {
            throw SemanticError.contextOverflow
        }
        let items = snapshot.document.items
        let named = fresh.flatMap { source in
            RevisionEvidence.sentences(in: source.text).flatMap { sentence in
                sentence.components(separatedBy: ", ").flatMap { clause in
                    RevisionEvidence(clause).referenceMatches(in: items)
                }
            }
        }
        let recentIDs = snapshot.recentEdit?.liveItemIDs(in: snapshot.document) ?? []
        let rank = named + recentIDs + items.reversed().map(\.id)
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        var seen = Set<Int>()
        var bytes = 0
        var candidates: [SemanticCandidate] = []
        for id in rank where seen.insert(id).inserted {
            guard let item = byID[id] else { continue }
            let group = item.group.map { ", group \($0)" } ?? ""
            let description = "\(id) [\(item.kind.rawValue)\(group)] \(Self.prefix(item.text, bytes: 720))"
            guard bytes + description.utf8.count <= 2_200 else { continue }
            candidates.append(SemanticCandidate(id: id, version: item.version, description: description,
                                                text: item.text, group: item.group))
            bytes += description.utf8.count
            if candidates.count == 12 { break }
        }
        let clarifications = Set(fresh.flatMap { source -> [Int] in
            let matches = RevisionEvidence(source.text).referenceMatches(in: items)
            return matches.count == 1 ? matches : []
        })
        let reconsidered = deferred.first {
            !$0.reconsidered && !$0.targets.isDisjoint(with: clarifications)
        }
        let offered = reconsidered.map { [$0.source] } ?? []
        let essential = Set(named.isEmpty ? Array(recentIDs.prefix(3)) + [items.last?.id].compactMap { $0 } : named)
        let itemTexts = Set(items.map { Self.comparableText($0.text) })
        let background = recent.filter { !itemTexts.contains(Self.comparableText($0.text)) }
        let additionsOnly = offered.isEmpty && !fresh.contains {
            RevisionEvidence($0.text).hasExplicitRemoval || RecentRevisionEdit.refersBack($0.text) || Self.hasEditCue($0.text)
        } && (named.isEmpty || fresh.allSatisfy { source in
            let evidence = RevisionEvidence(source.text)
            return RevisionEvidence.startsExplicitAddition(source.text) ||
                (evidence.referenceScores(in: items).map(\.count).max() ?? 0) <= 1 ||
                Self.describesDistinctDetail(source.text, in: items)
        })
        return SemanticRequest(stamp: stamp, fresh: fresh, reconsidered: offered, context: background,
                               candidates: candidates, essentialTargets: essential, additionsOnly: additionsOnly)
    }

    /// Validate and stage consumption together. The caller publishes only after rendering succeeds.
    mutating func applying(
        _ plan: SemanticPlan, request: SemanticRequest, batch: [RevisionSource], to snapshot: RevisionSnapshot
    ) throws -> RevisionDocument {
        guard plan.stamp == stamp, request.stamp == stamp, let last = batch.last,
              (batch.first?.id ?? 0) > consumedThrough else { throw SemanticError.stale }
        guard plan.actions.count <= SemanticRequest.maxActions else { throw RevisionError.invalidEdit }

        let document = snapshot.document
        let items = document.items
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let versions = Dictionary(uniqueKeysWithValues: request.candidates.map { ($0.id, $0.version) })
        let offered = request.fresh + request.reconsidered
        var touched = Set<Int>()
        var edits: [SemanticEdit] = []
        var newDeferrals: [DeferredEvidence] = []
        var resolved: [RevisionSource] = []
        var editedQuotes: [Int: [String]] = [:]

        for action in plan.actions {
            let cited = Self.normalise(action.quote).trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
            guard !cited.isEmpty, let source = offered.first(where: { $0.id == action.sourceID })
            else { throw RevisionError.invalidEdit }
            let sourceText = Self.normalise(source.text)
            guard let range = sourceText.range(of: cited, options: [.literal, .caseInsensitive]),
                  range.lowerBound == sourceText.startIndex || !Self.isWordCharacter(sourceText[sourceText.index(before: range.lowerBound)]),
                  range.upperBound == sourceText.endIndex || !Self.isWordCharacter(sourceText[range.upperBound])
            else { throw RevisionError.invalidEdit }
            let quote = String(sourceText[range])
            let isFresh = request.fresh.contains { $0.id == source.id }
            let evidence = RevisionEvidence(quote)
            let named = evidence.referenceMatches(in: items)
            let recentIDs = snapshot.recentEdit?.liveItemIDs(in: document) ?? []
            let referencesBack = RecentRevisionEdit.isStandaloneReference(quote)
            let possible = named.isEmpty && referencesBack ? recentIDs : named
            let target = action.target.flatMap { byID[$0] }
            if let id = action.target {
                guard let target, versions[id] == target.version, touched.insert(id).inserted else {
                    throw RevisionError.invalidTarget(id)
                }
            }
            let clarified = !isFresh && request.fresh.contains {
                guard let id = action.target else { return false }
                return RevisionEvidence($0.text).referenceMatches(in: items) == [id]
            }
            let group = try Self.validatedGroup(action.group, quote: quote, target: target, items: items)
            let edit: RevisionEdit?
            switch action.kind {
            case .note, .task:
                guard isFresh, action.target == nil, let text = action.text.map(Self.normalise),
                      !evidence.hasExplicitRemoval,
                      Self.groundedAddition(text, quote: quote) else { throw RevisionError.invalidEdit }
                let category: DictatedPoint.Category = action.kind == .task ? .action : .note
                edit = DictatedPoint(category: category, text: text).edit
            case .revise:
                guard let target, let old = action.old, let text = action.text else { throw RevisionError.invalidEdit }
                let spoken = RevisionEvidence.spokenItemCorrection(quote, items: items, recentIDs: recentIDs)
                let explicit = evidence.explicitReplacements(in: items).first { $0.id == target.id } ??
                    spoken.flatMap { $0.id == target.id ? $0 : nil }
                guard possible.count < 2 || clarified || explicit != nil else { throw RevisionError.invalidEdit }
                let proposed = explicit ?? ItemCorrection(id: target.id, oldWords: old, newWords: text)
                let change = evidence.narrowingQuantityCorrection(
                    proposed.completingDaypart(in: quote, document: document), in: target
                )
                let correction = try RevisionEngine.correction(change, in: document)
                let weekdays = items.filter(RevisionEvidence.namesWeekday)
                let choices = items.filter(RevisionEvidence.isShortChoice)
                guard case let .update(_, revised) = correction, explicit != nil || (
                    (possible.isEmpty || possible == [target.id] || clarified) &&
                    (!evidence.isSubstantialRewrite(from: target.text, to: revised) ||
                     Self.hasEditCue(quote) || quote.localizedCaseInsensitiveContains(old)) &&
                    evidence.supportsCorrection(
                        from: target.text, to: revised,
                        hasReferenceTarget: referencesBack && (possible == [target.id] || clarified),
                        allowsWeekdayFragment: weekdays.map(\.id) == [target.id],
                        allowsShortChoice: choices.map(\.id) == [target.id]
                    )
                ) else { throw RevisionError.invalidEdit }
                edit = correction
            case .retract:
                guard let target, group == nil, RevisionEvidence.isUnconditionalRemoval(quote),
                      evidence.supportsRemoval(quote, of: target, among: items)
                else { throw RevisionError.invalidEdit }
                edit = .remove(id: target.id)
            case .group:
                guard let target, group != nil, possible == [target.id] else { throw RevisionError.invalidEdit }
                edit = nil
            case .deferInput:
                guard isFresh, action.target == nil, group == nil else { throw RevisionError.invalidEdit }
                let span = RevisionSource(id: source.id, origin: source.origin, text: quote)
                newDeferrals.append(DeferredEvidence(source: span, targets: Set(possible)))
                continue
            }
            if !isFresh {
                guard clarified else { throw RevisionError.invalidEdit }
                resolved.append(source)
            }
            editedQuotes[source.id, default: []].append(quote)
            edits.append(SemanticEdit(edit: edit, target: action.target, group: group, sourceID: source.id))
        }

        for item in newDeferrals {
            guard editedQuotes[item.source.id, default: []].allSatisfy({
                !$0.contains(item.source.text) && !item.source.text.contains($0)
            }) else { throw RevisionError.invalidEdit }
        }
        let result = try document.applyingSemantic(edits)
        deferred.removeAll { resolved.contains($0.source) }
        for index in deferred.indices where request.reconsidered.contains(deferred[index].source) {
            deferred[index].reconsidered = true
        }
        for item in newDeferrals where !deferred.contains(where: { $0.source == item.source }) {
            deferred.append(item)
        }
        consumedThrough = last.id
        recent = Array((recent + request.fresh).suffix(4))
        while recent.reduce(0, { $0 + $1.text.utf8.count }) > 900 { recent.removeFirst() }
        advanceRevision()
        return result
    }

    private static func validatedGroup(
        _ proposed: String?, quote: String, target: RevisionItem?, items: [RevisionItem]
    ) throws -> String? {
        guard let proposed else { return nil }
        let group = normalise(proposed)
        guard !group.isEmpty, group.utf8.count <= 80,
              quote.localizedCaseInsensitiveContains(group) ||
              (target != nil && items.contains { $0.group?.caseInsensitiveCompare(group) == .orderedSame })
        else { throw RevisionError.invalidEdit }
        return group
    }

    static func groundedAddition(_ text: String, quote: String) -> Bool {
        guard !text.isEmpty, !RevisionEvidence.editableContent(in: quote).isEmpty else { return false }
        let words: (String) -> [Substring] = { $0.lowercased().split { !$0.isLetter && !$0.isNumber } }
        // Require spoken words in sequence so a proposal cannot reorder values or their subjects.
        let proposed = words(text)
        guard !proposed.isEmpty else { return false }
        var spoken = words(quote)[...]
        let qualifiers: Set<Substring> = ["only", "no", "not", "never", "unless", "except", "without", "until", "perhaps"]
        guard Set(spoken).intersection(qualifiers).isSubset(of: Set(proposed)) else { return false }
        for word in proposed {
            guard let match = spoken.firstIndex(of: word) else { return false }
            spoken = spoken[spoken.index(after: match)...]
        }
        return true
    }

    private static func normalise(_ value: String) -> String {
        value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    private static func hasEditCue(_ text: String) -> Bool {
        text.firstMatch(
            of: #/\b(?:actually|instead|rather than|move|change|only|except|correction|make (?:the|that|it))\b/#.ignoresCase()
        ) != nil
    }

    private static func describesDistinctDetail(_ text: String, in items: [RevisionItem]) -> Bool {
        let words = comparableText(text).split(separator: " ")
        let matches = RevisionEvidence(text).referenceMatches(in: items)
        guard !matches.isEmpty else { return true }
        return items.filter { matches.contains($0.id) }.allSatisfy { item in
            let earlier = comparableText(item.text).split(separator: " ")
            let shared = zip(words, earlier).prefix { $0.0 == $0.1 }.count
            let newDetail = words.dropFirst(shared)
            return shared >= 3 && earlier.count == shared + 1 && newDetail.count >= 3 &&
                ["is", "are", "has", "have"].contains(newDetail.dropFirst().first ?? "")
        }
    }

    private static func comparableText(_ value: String) -> String {
        normalise(value).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
    }

    private static func prefix(_ value: String, bytes: Int) -> String {
        let utf8 = value.utf8.prefix(bytes)
        return String(decoding: utf8, as: UTF8.self)
    }
}
