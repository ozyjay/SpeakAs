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
