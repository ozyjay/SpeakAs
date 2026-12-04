import Foundation

struct AdaptiveRevisionBuffer {
    private(set) var sources: [RevisionSource] = []
    private(set) var bytes = 0
    private(set) var deadline: ContinuousClock.Instant?
    private var oldest: ContinuousClock.Instant?

    func wouldOverflow(with source: RevisionSource) -> Bool {
        !sources.isEmpty && bytes + source.text.utf8.count > SemanticRequest.inputBytes
    }

    mutating func append(_ source: RevisionSource, at time: ContinuousClock.Instant) {
        oldest = oldest ?? time
        sources.append(source)
        bytes += source.text.utf8.count
        schedule(at: time)
    }

    mutating func schedule(at time: ContinuousClock.Instant, preview: String = "") {
        guard let oldest, let source = sources.last else { return }
        let text = preview.isEmpty ? source.text : preview
        deadline = bytes >= SemanticRequest.inputBytes ? time : min(
            oldest.advanced(by: .seconds(4)), time.advanced(by: Self.delay(for: text))
        )
    }

    mutating func take() -> [RevisionSource] {
        let pending = sources
        self = Self()
        return pending
    }

    static func delay(for text: String) -> Duration {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let last = text.last, ".!?".contains(last) { return .milliseconds(350) }
        if text.firstMatch(of: #/(?:,\s*$|\b(?:and|but|because|unless|if|only|actually|instead|rather than|correction)\s*$)/#.ignoresCase()) != nil ||
            text.firstMatch(of: #/^(?:actually|correction|except|only if)\b/#.ignoresCase()) != nil {
            return .milliseconds(2_200)
        }
        return .milliseconds(1_500)
    }
}
