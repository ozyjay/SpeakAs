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
            var inheritedIntent: Clause.Intent = .unspecified
            let startsWithCorrection = sentence.firstMatch(of: #/^(?:actually|correction)\b/#.ignoresCase()) != nil
            for part in sentence.components(separatedBy: ", ") {
                let exception = inheritedIntent == .confirmation &&
                    part.firstMatch(of: #/^(?:but )?(?:on|at|during) .+? it\b/#.ignoresCase()) != nil
                let standaloneAction = !startsWithCorrection &&
                    (Self.isStandalonePurchase(part) || Self.isStandaloneErrand(part))
                let partIntent: Clause.Intent = exception || standaloneAction
                    ? .addition : Self.intent(of: part)
                // Dictation can put a comma between the assignee and the task.
                if partIntent != .unspecified { inheritedIntent = partIntent }
                clauses.append(Clause(
                    text: part,
                    intent: isEnglish ? inheritedIntent : .unspecified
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

    static func editableContent(in transcript: String) -> String {
        let sentences = sentences(in: transcript)
        let editable = sentences.compactMap { sentence -> String? in
            if let negated = sentence.firstMatch(
                of: #/^(?:please )?(?:don['’]t|do not) (?:remove|drop|delete|omit|scratch|discard|get rid of|change|move|replace|update) [^,.!?]+? (?:requirement|item|point|bullet|note|section)\b/#.ignoresCase()
            ) {
                return sentence[negated.range.upperBound...].firstMatch(
                    of: #/(?:,? (?:and|but) |, )((?:also |please )?(?:add|include|ask|assign)\b.+)$/#.ignoresCase()
                ).map { String($0.1) }
            }
            let question = sentence.firstMatch(
                of: #/^(?:what if|(?:what|where|when|who|why) (?:happened|is|are|was|were|did|do|does|will|would|should)|(?:did|have) we)\b/#.ignoresCase()
            ) != nil
            let statusQuestion = sentence.hasSuffix("?") &&
                sentence.firstMatch(of: #/^(?:is|are|was|were|has|have|does|do|did)\b/#.ignoresCase()) != nil
            return question || statusQuestion ? nil : sentence
        }
        return editable == sentences ? transcript : editable.joined(separator: " ")
    }

    /// Return complete observations verbatim when the turn contains only observations.
    static func standaloneObservations(in transcript: String) -> [String]? {
        let sentences = sentences(in: transcript)
        guard !sentences.isEmpty else { return nil }
        var observations: [String] = []
        for sentence in sentences {
            guard let content = observationContent(sentence) else { return nil }
            if !words(in: String(content)).isEmpty { observations.append(sentence) }
        }
        return observations
    }

    static func repeatsSingleWord(_ transcript: String, in document: RevisionDocument) -> Bool {
        guard let word = transcript.wholeMatch(of: #/([\p{L}]+)[.!?]?/#)?.1 else { return false }
        return document.items.contains { words(in: $0.text).contains(word.lowercased()) }
    }

    private static func observationContent(_ text: String) -> Substring? {
        guard let match = text.wholeMatch(
            of: #/(?:(?:and|but|also) )?I (?:(?:do not|don['’]t|do) )?(?:see|saw|notice|noticed)\b(.*)/#.ignoresCase()
        ) else { return nil }
        // A sentence can start with an observation and then explicitly request an edit.
        guard match.1.firstMatch(
            of: #/(?:[,;]\s*(?:(?:and|but|now|then)\s+)?|\b(?:and|but|then) )(?:(?:then|also|please) )?(?:add|ask|assign|buy|change|correct|drop|include|move|remove|replace|update)\b/#.ignoresCase()
        ) == nil else { return nil }
        return match.1
    }

    func standalonePurchase(matching proposed: String) -> String? {
        guard isEnglish else { return nil }
        return clauses.first { clause in
            clause.intent == .addition &&
                Self.isStandalonePurchase(clause.text) &&
                Self.words(in: clause.text) == Self.words(in: proposed)
        }?.text
    }

    func supportsCorrection(
        from old: String, to revised: String, hasReferenceTarget: Bool = false,
        allowsWeekdayFragment: Bool = false, allowsShortChoice: Bool = true
    ) -> Bool {
        let original = Self.words(in: old)
        let proposed = Self.words(in: revised)
        guard original != proposed else { return false }
        let source = clauses.filter { $0.intent == .unspecified }
        let inserted = Set(proposed).subtracting(original)
        let anchors = Set(original).intersection(proposed).filter { word in
            word.contains(where: \.isLetter) && !Self.scheduleWords.contains(word) &&
                !Self.purchaseVerbs.contains(word) && !Self.genericTargetWords.contains(word)
        }
        let replacesShortChoice = allowsShortChoice && old.wholeMatch(of: Self.shortChoice) != nil &&
            revised.wholeMatch(of: Self.shortChoice) != nil
        return source.contains { clause in
            guard inserted.isSubset(of: clause.words) else { return false }
            // A shorter restatement alone cannot justify deleting stored details.
            if inserted.isEmpty, !Set(original).isSubset(of: clause.words) { return false }
            if !anchors.isDisjoint(with: clause.words) { return true }
            if !original.isEmpty, Set(original).isSubset(of: clause.words) { return true }
            if !anchors.isEmpty && hasReferenceTarget && RecentRevisionEdit.isStandaloneReference(clause.text) {
                return true
            }
            if replacesShortChoice, Self.words(in: clause.text) == proposed + ["instead"] { return true }
            return allowsWeekdayFragment && Self.isWeekdayReplacement(original, proposed, clause: clause)
        }
    }

    private static func isWeekdayReplacement(_ original: [String], _ proposed: [String], clause: Clause) -> Bool {
        let oldDays = original.filter(weekdays.contains)
        let newDays = proposed.filter(weekdays.contains)
        return oldDays.count == 1 && newDays.count == 1 && oldDays != newDays &&
            words(in: clause.text) == ["actually"] + newDays &&
            original.filter { !weekdays.contains($0) } == proposed.filter { !weekdays.contains($0) }
    }

    static func namesWeekday(_ item: RevisionItem) -> Bool {
        !weekdays.isDisjoint(with: words(in: item.text))
    }

    static func isShortChoice(_ item: RevisionItem) -> Bool {
        item.text.wholeMatch(of: shortChoice) != nil
    }

    private static let shortChoice = #/use [\p{L}\p{N}-]+[.!?]?/#.ignoresCase()

    func referenceMatches(in items: [RevisionItem]) -> [Int] {
        let matches = referenceScores(in: items)
        guard let best = matches.map(\.count).max(), best > 0 else { return [] }
        return matches.filter { $0.count == best }.map(\.id)
    }

    func referenceScores(in items: [RevisionItem]) -> [(id: Int, count: Int)] {
        let referenceWords: Set<String> = [
            "actually", "please", "make", "change", "move", "update", "remove", "replace",
            "keep", "switch", "correct", "drop", "last", "one", "point", "item", "bullet",
        ]
        let terms = clauses.reduce(into: Set<String>()) { $0.formUnion($1.words.filter { $0.contains(where: \.isLetter) }) }
            .subtracting(referenceWords).subtracting(Self.scheduleWords)
        return items.map { ($0.id, terms.intersection(Self.words(in: $0.text)).count) }
    }

    func supportsReviewedAddition(_ text: String, quote: String) -> Bool {
        let words = Self.words(in: text)
        return !words.isEmpty && clauses.contains {
            ($0.intent == .unspecified || $0.intent == .addition) &&
                $0.text.localizedCaseInsensitiveContains(quote) && Set(words).isSubset(of: Self.words(in: quote))
        }
    }

    func isDirectTask(_ text: String) -> Bool {
        guard isEnglish, Self.isStandaloneErrand(text) else { return false }
        let task = Self.words(in: text)
        return clauses.contains { clause in
            guard clause.intent == .addition || clause.intent == .unspecified else { return false }
            let spoken = Self.words(in: clause.text)
            return Array(spoken.suffix(task.count)) == task
        }
    }

    var hasActionRequest: Bool {
        clauses.contains { clause in
            if clause.intent == .addition { return true }
            guard clause.intent == .unspecified, !clause.text.isEmpty else { return false }
            let tagger = NLTagger(tagSchemes: [.lexicalClass])
            tagger.string = clause.text
            return tagger.tag(at: clause.text.startIndex, unit: .word, scheme: .lexicalClass).0 == .verb
        }
    }

    func isSubstantialRewrite(from original: String, to revised: String) -> Bool {
        let before = Set(Self.words(in: original))
        let lost = before.subtracting(Self.words(in: revised))
        return lost.count >= 2 && lost.count * 2 >= before.count
    }

    func explicitReplacements(in items: [RevisionItem]) -> [ItemCorrection] {
        guard isEnglish else { return [] }
        let requests = clauses.filter { $0.intent == .unspecified }.flatMap { clause in
            let choices = clause.text.matches(of: #/(?:^|\band )(?:please |let['’]s )?(?:use|choose|select) ([\p{L}\p{N}-]+) (?:instead of|rather than) ([\p{L}\p{N}-]+)(?=[.!?]?$| and (?:add|ask|assign|change|move|remove|replace|use|choose|select)\b)/#.ignoresCase())
            let replacements = clause.text.matches(of: #/(?:^|\band )(?:please |let['’]s )?replace ([\p{L}\p{N}-]+) with ([\p{L}\p{N}-]+)(?=[.!?]?$| and (?:add|ask|assign|change|move|remove|replace|use|choose|select)\b)/#.ignoresCase())
            return choices.map { (old: $0.2, new: $0.1) } + replacements.map { (old: $0.1, new: $0.2) }
        }
        return requests.compactMap { request in
            let oldWord = NSRegularExpression.escapedPattern(for: String(request.old))
            let pattern = "(?<![\\p{L}\\p{N}-])\(oldWord)(?![\\p{L}\\p{N}-])"
            guard let token = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
            let matches = items.flatMap { item in
                token.matches(in: item.text, range: NSRange(item.text.startIndex..., in: item.text)).map {
                    (item: item, range: $0.range)
                }
            }
            guard matches.count == 1, let match = matches.first,
                  let span = Range(match.range, in: match.item.text) else { return nil }
            return ItemCorrection(
                id: match.item.id, oldWords: String(match.item.text[span]), newWords: String(request.new)
            )
        }
    }

    static func spokenItemCorrection(
        _ phrase: String, items: [RevisionItem], recentIDs: [Int]
    ) -> ItemCorrection? {
        if let request = phrase.wholeMatch(
            of: #/actually[,]? I (?:want|need|would like) ([\p{L}-]+ ([\p{L}-]+))[.!]?/#.ignoresCase()
        ), [.adjective, .noun].contains(leadingLexicalClass(in: String(request.1))) {
            let subject = request.2.lowercased()
            let matching = items.filter { words(in: $0.text).contains(subject) }
            guard matching.count == 1, let item = matching.first,
                  let object = item.text.wholeMatch(
                      of: #/(?:buy|get|pick up|order|purchase) (?:(?:some|a|an|the) )?([\p{L}-]+)[.!]?/#.ignoresCase()
                  ), object.1.caseInsensitiveCompare(subject) == .orderedSame else { return nil }
            return ItemCorrection(id: item.id, oldWords: String(object.1), newWords: String(request.1))
        }

        guard let repair = phrase.wholeMatch(
            of: #/(?:and )?((?:some|a|an|the) ([\p{L}-]+))[,]? I mean[.!]?/#.ignoresCase()
        ), recentIDs.count == 1, let id = recentIDs.first,
           RevisionEvidence(phrase).referenceMatches(in: items) == [id],
           let item = items.first(where: { $0.id == id && $0.kind == .fact }),
           let fragment = item.text.wholeMatch(of: #/([\p{L}-]+) ([\p{L}-]+)[.!]?/#),
           fragment.2.caseInsensitiveCompare(repair.2) == .orderedSame
        else { return nil }
        guard leadingLexicalClass(in: item.text) == .adjective else { return nil }
        return ItemCorrection(
            id: item.id, oldWords: "\(fragment.1) \(fragment.2)",
            newWords: String(repair.1.prefix(1)).uppercased() + repair.1.dropFirst()
        )
    }

    private static func leadingLexicalClass(in text: String) -> NLTag? {
        let text = text.lowercased()
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        return tagger.tag(at: text.startIndex, unit: .word, scheme: .lexicalClass).0
    }

    func isReplacementEcho(_ text: String, of change: ItemCorrection) -> Bool {
        let words = Self.words(in: text)
        let newValue = Self.words(in: change.newWords)
        return words == newValue || words == ["choose"] + newValue || words == ["select"] + newValue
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

    var hasExplicitRemoval: Bool {
        clauses.contains { Self.intent(of: $0.text) == .removal }
    }

    static func isUnconditionalRemoval(_ text: String) -> Bool {
        RevisionEvidence(text).hasExplicitRemoval &&
            text.firstMatch(of: #/\b(?:if|unless|when|provided that)\b/#.ignoresCase()) == nil
    }

    static func startsExplicitAddition(_ text: String) -> Bool {
        text.firstMatch(
            of: #/^(?:(?:one more thing|also)[, ]+)?(?:(?:let['’]s|please|and)\s+)*(?:add|include|ask|assign)\b/#.ignoresCase()
        ) != nil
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
        if text.range(of: #"(?i)^\W*(?:please\s+)?(?:remove|drop|delete|omit|scratch|discard|get rid of)\b"#,
                      options: .regularExpression) != nil {
            return .removal
        }
        if observationContent(text) != nil ||
            text.range(of: #"(?i)^\W*(?:also\b|(?:and\s+)?(?:please\s+|(?:can|could|would) you\s+(?:also\s+)?)?(?:add|include|ask|assign)\b|(?:one|another|an) action item\b|and\b.*\b(?:as well|too)\W*$)"#,
                      options: .regularExpression) != nil {
            return .addition
        }
        if text.range(
            of: #"(?i)^\W*(?:just to (?:repeat|confirm)|same\b|(?:leave|keep)\b.*\b(?:as is|where it is|the same|the deadline)\b)|\b(?:as planned|still (?:needs?|required|closes?|opens?|shuts?))\b"#,
            options: .regularExpression
        ) != nil {
            return .confirmation
        }
        return .unspecified
    }

    private static let purchaseVerbs: Set<String> = ["buy", "order", "purchase"]

    private static func isStandalonePurchase(_ text: String) -> Bool {
        guard let verb = text.firstMatch(of: #/^(?:please )?([\p{L}]+)\s+/#.ignoresCase())?.1,
              purchaseVerbs.contains(verb.lowercased()) else { return false }
        return !hasReplacementCue(text)
    }

    private static func isStandaloneErrand(_ text: String) -> Bool {
        text.firstMatch(of: #/^(?:please )?(?:return|pick up|collect|clean|oil|check|pack|send|rinse)\b\s+\S/#.ignoresCase()) != nil &&
            !hasReplacementCue(text)
    }

    private static func hasReplacementCue(_ text: String) -> Bool {
        text.firstMatch(of: #/\b(?:instead|rather than|replace|change|switch)\b/#.ignoresCase()) != nil
    }

    private static let commonWords: Set<String> = [
            "a", "an", "and", "are", "as", "at", "be", "by", "do", "for", "from", "in",
            "is", "it", "of", "on", "or", "should", "some", "that", "the", "their", "them", "they",
            "this", "to", "use", "was", "we", "will", "with",
    ]

    private static let weekdays: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
    ]

    private static let scheduleWords = weekdays.union([
        "today", "tomorrow", "morning", "afternoon", "evening", "night", "am", "pm",
        "weekday", "weekdays", "weekend", "weekends", "noon", "midday", "midnight",
    ])

    private static let genericTargetWords: Set<String> = [
        "before", "after", "until", "same", "still", "also", "instead", "pick", "up",
    ]

    private static func words(in text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
            .filter { !commonWords.contains($0) }
    }
}
