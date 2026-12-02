import Foundation
import NaturalLanguage

/// Keeps the wording of a longer dictation while attaching explicit continuations to their point.
struct DictationSegments {
    let sentences: [String]
    let isEnglish: Bool

    init(_ text: String) {
        sentences = RevisionEvidence.sentences(in: text)
        isEnglish = NLLanguageRecognizer.dominantLanguage(for: text) == .english
    }

    var completePoints: [String] {
        var points: [String] = []
        for sentence in sentences {
            let text = sentence.replacingOccurrences(
                of: #"(?i)^(?:okay(?:\s+so)?|right|um|uh)[,\s]+"#, with: "", options: .regularExpression
            )
            guard !text.isEmpty,
                  text.range(of: #"(?i)^this is (?:the|a) (?:handover|recap|summary)\b"#,
                             options: .regularExpression) == nil else { continue }
            if let previous = points.last, Self.isContinuation(text, of: previous) {
                points[points.count - 1] += " " + text
            } else {
                points.append(text.prefix(1).uppercased() + text.dropFirst())
            }
        }
        return points
    }

    static func isContinuation(_ text: String, of previous: String) -> Bool {
        if text.range(
            of: #"(?i)^(?:include\b|only (?:if|after|when)\b|(?:it|they) (?:needs?|must have)\b)|\bneeds? it\b"#,
            options: .regularExpression
        ) != nil {
            return true
        }
        let subjectPattern = #"(?i)^the \w+ (?=needs?\b)"#
        guard let subject = text.range(of: subjectPattern, options: .regularExpression) else { return false }
        let noun = text[subject].split(separator: " ")[1]
        return previous.range(of: "\\b\(NSRegularExpression.escapedPattern(for: String(noun)))\\b",
                              options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func procurementQuantity(in text: String) -> Substring? {
        guard let firstWord = text.firstMatch(of: #/^(?:order|purchase|buy|source|stock|supply) ([\p{L}\p{N}]+)\b/#.ignoresCase())?.1
        else { return nil }
        let remainder = text[firstWord.endIndex...]
        let nextWord = remainder.split(whereSeparator: \.isWhitespace).first
        guard isQuantity(firstWord), !remainder.hasPrefix("-"),
              nextWord.map({ !isQuantity($0) }) ?? true else { return nil }
        return firstWord
    }

    static func isQuantity(_ word: Substring) -> Bool {
        guard !word.isEmpty, word.allSatisfy({ $0.isLetter || $0.isNumber }) else { return false }
        if Int(word) != nil { return true }
        let numbers = NumberFormatter()
        numbers.locale = Locale(identifier: "en_AU")
        numbers.numberStyle = .spellOut
        return numbers.number(from: String(word).lowercased()) != nil
    }
}
