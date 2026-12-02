import Foundation
import NaturalLanguage

/// Checks a model proposal against the wording that the speaker supplied in this turn.
struct RevisionEvidence {
    private struct Clause {
        let text: String
        var words: Set<String> { Set(RevisionEvidence.words(in: text)) }
        let intent: Intent

        enum Intent {
            case addition
            case confirmation
            case removal
            case unspecified
        }
    }

    private let clauses: [Clause]
    private let isEnglish: Bool

    init(_ transcript: String) {
        let isEnglish = NLLanguageRecognizer.dominantLanguage(for: transcript) == .english
        self.isEnglish = isEnglish
        var clauses: [Clause] = []
        for sentence in Self.sentences(in: transcript) {
            let intent = Self.intent(of: sentence)
            for part in sentence.components(separatedBy: ", ") {
                let partIntent = Self.intent(of: part)
                clauses.append(Clause(
                    text: part,
                    intent: isEnglish ? (partIntent == .unspecified ? intent : partIntent) : .unspecified
                ))
            }
        }
        self.clauses = clauses
    }

    static func sentences(in transcript: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = transcript
        return tokenizer.tokens(for: transcript.startIndex..<transcript.endIndex).map {
            transcript[$0].trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func supportsCorrection(from old: String, to revised: String) -> Bool {
        let original = Self.words(in: old)
        let proposed = Self.words(in: revised)
        let source = clauses.filter { $0.intent == .unspecified }
        let inserted = Set(proposed).subtracting(original)
        if inserted.isEmpty {
            return original != proposed && source.contains { Self.words(in: $0.text) == proposed }
        }
        return inserted.isSubset(of: source.reduce(into: Set<String>()) { $0.formUnion($1.words) })
    }

    func supportsAddition(_ text: String, alongside existing: [String]) -> Bool {
        let proposed = Self.words(in: text)
        guard !proposed.isEmpty else { return false }
        let previous = existing.map(Self.words)
        guard !previous.contains(proposed) else { return false }

        let source = clauses.filter { $0.intent == .unspecified || $0.intent == .addition }
        let spoken = source.reduce(into: Set<String>()) { $0.formUnion($1.words) }
        let newWords = Set(proposed).subtracting(previous.reduce(into: Set<String>()) { $0.formUnion($1) })
        if !newWords.isEmpty { return !newWords.isDisjoint(with: spoken) }

        // A new point can reuse familiar words in a different order.
        return source.contains { Self.words(in: $0.text) == proposed }
    }

    func supportsRemoval(_ request: String, of item: RevisionItem, among items: [RevisionItem]) -> Bool {
        let quote = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quote.isEmpty, !isEnglish || clauses.contains(where: {
            $0.intent == .removal && $0.text.localizedCaseInsensitiveContains(quote)
        }) else { return false }

        let terms = Set(Self.words(in: quote))
        let targetOverlap = terms.intersection(Self.words(in: item.text)).count
        return targetOverlap > 0 && items.allSatisfy {
            $0.id == item.id || terms.intersection(Self.words(in: $0.text)).count < targetOverlap
        }
    }

    func repeatsHandover(_ text: String, change: ItemCorrection, in document: RevisionDocument) -> Bool {
        let sentences = Self.sentences(in: text)
        guard isEnglish, let item = document.items.first(where: { $0.id == change.id }),
              let first = sentences.first,
              let transfer = first.wholeMatch(of: #/(.+?) (?:is taking over|takes over|has taken over) (.+?) from (.+?)[.!?]?/#.ignoresCase()),
              transfer.1.caseInsensitiveCompare(change.newWords) == .orderedSame,
              transfer.3.caseInsensitiveCompare(change.oldWords) == .orderedSame,
              item.text.localizedCaseInsensitiveContains(transfer.2),
              clauses.contains(where: { $0.text.localizedCaseInsensitiveContains(transfer.0) })
        else { return false }

        return sentences.dropFirst().allSatisfy {
            Self.intent(of: $0) == .confirmation &&
                $0.range(of: #"(?i)\b(?:and|but|also)\s+(?:also\s+)?(?:add|include|ask|assign|schedule)\b"#,
                         options: .regularExpression) == nil
        }
    }

    func resolvingSubject(in text: String, against items: [RevisionItem]) -> String {
        guard isEnglish,
              let reference = text.firstMatch(of: #/^(?:On|At|During) [^,.!?]+? (it) ([\p{L}]+)\b/#.ignoresCase())
        else { return text }

        // Use the preceding source clause only when it names a subject for the same predicate.
        let predicate = NSRegularExpression.escapedPattern(for: String(reference.2))
        let subjectPattern = "(?i)^((?:the|this|that|our) [\\p{L}\\p{N} -]+?) (?:still |normally |usually )?\(predicate)\\b"
        let sources = clauses.indices.filter { clauses[$0].text.localizedCaseInsensitiveContains(reference.0) }
        guard sources.count == 1, let sourceIndex = sources.first, sourceIndex > 0,
              let pattern = try? Regex(subjectPattern),
              let match = clauses[sourceIndex - 1].text.firstMatch(of: pattern),
              let subject = match.output[1].substring
        else { return text }

        let namedSubject = String(subject)
        guard namedSubject.range(of: #"\b(?:and|or)\b"#, options: [.regularExpression, .caseInsensitive]) == nil
        else { return text }
        let existingMatches = items.filter {
            $0.text.range(of: "^" + NSRegularExpression.escapedPattern(for: namedSubject) + "\\b",
                          options: [.regularExpression, .caseInsensitive]) != nil
        }
        guard existingMatches.count == 1 else { return text }
        return text.replacingCharacters(
            in: reference.1.startIndex..<reference.1.endIndex,
            with: namedSubject.prefix(1).lowercased() + namedSubject.dropFirst()
        )
    }

    func repeatsDeadline(_ text: String, change: ItemCorrection, in document: RevisionDocument) -> Bool {
        // A deadline-only restatement can be an echo of the update even if it omits the owner.
        guard isEnglish,
              let point = text.wholeMatch(of: #/(.+?) (?:is due|needs? to (?:go out|be sent|be completed|be submitted)) (?:by |on )?((?:Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday) (?:morning|afternoon|evening|night))[.!?]?/#.ignoresCase()),
              change.newWords.localizedCaseInsensitiveContains(point.2),
              let item = document.items.first(where: { $0.id == change.id }),
              item.text.localizedCaseInsensitiveContains(point.1),
              clauses.contains(where: {
                  $0.intent == .unspecified && $0.text.localizedCaseInsensitiveContains(point.0)
              })
        else { return false }
        return true
    }

    func narrowingQuantityCorrection(_ change: ItemCorrection, in item: RevisionItem) -> ItemCorrection {
        let replacement = change.newWords.trimmingCharacters(in: .whitespacesAndNewlines)
        let newQuantity = DictationSegments.procurementQuantity(in: replacement) ?? replacement[...]
        guard let oldQuantity = DictationSegments.procurementQuantity(in: item.text),
              let quotedRange = item.text.range(of: change.oldWords, options: .literal),
              quotedRange.lowerBound <= oldQuantity.startIndex, oldQuantity.endIndex <= quotedRange.upperBound,
              DictationSegments.isQuantity(newQuantity),
              supportsQuantityOnlyChange(to: newQuantity, in: item) else { return change }
        return ItemCorrection(id: change.id, oldWords: String(oldQuantity), newWords: String(newQuantity))
    }

    func repeatsQuantityCorrection(_ text: String, change: ItemCorrection, in document: RevisionDocument) -> Bool {
        guard DictationSegments.isQuantity(change.newWords[...]),
              let item = document.items.first(where: { $0.id == change.id }),
              let restatement = text.wholeMatch(of: #/(.+?) (?:is now|should be) ([\p{L}\p{N}]+)([^,.!?]*)(?:, with the same [^.!?]+)?[.!?]?/#.ignoresCase()),
              restatement.2.caseInsensitiveCompare(change.newWords) == .orderedSame,
              text.range(of: #"(?i)\b(?:and|but|also)\s+(?:also\s+)?(?:add|include|ask|assign|schedule)\b"#,
                         options: .regularExpression) == nil,
              matchesOrderTopic("\(restatement.1) \(restatement.3)", in: item),
              supportsQuantityOnlyChange(to: restatement.2, in: item) else { return false }
        return true
    }

    private func supportsQuantityOnlyChange(to quantity: Substring, in item: RevisionItem) -> Bool {
        guard isEnglish, clauses.contains(where: { $0.text.localizedCaseInsensitiveContains("with the same") })
        else { return false }
        let value = NSRegularExpression.escapedPattern(for: String(quantity))
        guard let pattern = try? Regex("(?i)^make (.+?) \\b\(value)\\b([^.!?]*)[.!?]?$") else { return false }
        return clauses.contains {
            guard let match = $0.text.wholeMatch(of: pattern),
                  let topic = match.output[1].substring, let qualifier = match.output[2].substring else { return false }
            return matchesOrderTopic("\(topic) \(qualifier)", in: item)
        }
    }

    private func matchesOrderTopic(_ topic: String, in item: RevisionItem) -> Bool {
        let terms = Self.words(in: topic)
        let existing = Set(Self.words(in: item.text))
        return terms.count >= 2 && terms.allSatisfy { existing.contains($0) || existing.contains($0 + "s") }
    }

    private static func intent(of text: String) -> Clause.Intent {
        if text.range(of: #"(?i)^\W*(?:please\s+)?(?:remove|drop|delete|omit|scratch|discard)\b"#,
                      options: .regularExpression) != nil {
            return .removal
        }
        if text.range(of: #"(?i)^\W*(?:also\b|(?:and\s+)?(?:add|include)\b|and\b.*\b(?:as well|too)\W*$)"#,
                      options: .regularExpression) != nil {
            return .addition
        }
        if text.range(
            of: #"(?i)^\W*(?:just to (?:repeat|confirm)|same\b|(?:leave|keep)\b.*\b(?:as is|where it is|the same|the deadline)\b)|\b(?:as planned|still (?:needs?|required|closes?|opens?))\b"#,
            options: .regularExpression
        ) != nil {
            return .confirmation
        }
        return .unspecified
    }

    private static let commonWords: Set<String> = [
            "a", "an", "and", "are", "as", "at", "be", "by", "do", "for", "from", "in",
            "is", "it", "of", "on", "or", "should", "some", "that", "the", "their", "them", "they",
            "this", "to", "use", "was", "we", "will", "with",
    ]

    private static func words(in text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
            .filter { !commonWords.contains($0) }
    }
}
