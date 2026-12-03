import CoreMedia
import XCTest
@testable import SpeakAs

final class CaptureSchedulingTests: XCTestCase {
    func testVolatileRangesAreReplaceableAndFinalRangesAreAcceptedOnce() {
        var timeline = SpeechTimeline()
        XCTAssertNil(timeline.receive(span("Wednesday morning", range: 0..<2)))
        XCTAssertEqual(timeline.preview, "Wednesday morning")
        XCTAssertNil(timeline.receive(span("Wednesday evening", range: 0..<2)))
        XCTAssertEqual(timeline.preview, "Wednesday evening")
        XCTAssertEqual(timeline.receive(span("Wednesday evening", range: 0..<2, final: true)), "Wednesday evening")
        XCTAssertTrue(timeline.preview.isEmpty)
        XCTAssertNil(timeline.receive(span("Wednesday evening", range: 0..<2, final: true)))
        XCTAssertNil(timeline.receive(span("Monday", range: 0..<2)))
        XCTAssertEqual(timeline.receive(span("Add offline support", range: 3..<4, final: true)), "Add offline support")
    }

    func testAdaptiveTimingKeepsAHardDeadlineAndFlushesOnlyStableInput() {
        let start = ContinuousClock.now
        var scheduler = AdaptiveRevisionBuffer()
        let stable = RevisionSource(id: 1, origin: .finalSpeech, text: "Use the north door.")
        scheduler.append(stable, at: start)
        XCTAssertEqual(scheduler.deadline, start.advanced(by: .milliseconds(350)))
        scheduler.schedule(at: start.advanced(by: .milliseconds(200)), preview: "unless")
        XCTAssertEqual(scheduler.deadline, start.advanced(by: .milliseconds(2_400)))
        scheduler.schedule(at: start.advanced(by: .seconds(3)), preview: "actually")
        XCTAssertEqual(scheduler.deadline, start.advanced(by: .seconds(4)))
        XCTAssertEqual(scheduler.take(), [stable])
        XCTAssertNil(scheduler.deadline)
        XCTAssertTrue(scheduler.take().isEmpty)
        XCTAssertEqual(AdaptiveRevisionBuffer.delay(for: "Use the north door"), .milliseconds(1_500))
    }

    func testAdaptiveFlushesACompletedThoughtSoonerThanTheFixedPause() {
        let endOfSpeech = ContinuousClock.now
        var scheduler = AdaptiveRevisionBuffer()
        scheduler.append(RevisionSource(id: 1, origin: .finalSpeech, text: "Use the north door."), at: endOfSpeech)
        let fixed = endOfSpeech.advanced(by: .milliseconds(1_500))
        XCTAssertEqual(scheduler.deadline?.duration(to: fixed), .milliseconds(1_150))
        scheduler.schedule(at: endOfSpeech, preview: "unless")
        XCTAssertEqual(scheduler.deadline?.duration(to: fixed), .milliseconds(-700))
    }

    @MainActor
    func testClearDiscardsOldInferenceAndPreferenceAppliesToNewDocument() async throws {
        let name = "CaptureSchedulingTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let inference = PausedFirstInference()
        let capture = Capture(defaults: defaults, inference: inference)
        capture.preferMVP2 = true
        capture.typed = "First document"
        capture.submitTyped()
        await inference.waitUntilPaused()
        capture.preferMVP2 = false
        XCTAssertEqual(capture.usesMVP2, true)
        capture.clear()
        XCTAssertNil(capture.usesMVP2)
        XCTAssertEqual(capture.pendingCount, 0)

        capture.preferMVP2 = true
        capture.typed = "Second document"
        capture.submitTyped()
        await inference.resumeFirstRequest()
        for _ in 0..<100 where capture.processing { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(capture.output, "• Second document")
        XCTAssertEqual(capture.pendingCount, 0)
    }

    @MainActor
    func testBacklogKeepsAcceptedInputAndLeavesOverflowInTheTypedField() async throws {
        let name = "CaptureSchedulingTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let inference = PausedFirstInference()
        let capture = Capture(defaults: defaults, inference: inference)
        capture.preferMVP2 = true
        capture.typed = "First document"
        capture.submitTyped()
        await inference.waitUntilPaused()
        for index in 2...32 {
            capture.typed = "Queued input \(index)"
            capture.submitTyped()
        }
        capture.typed = "Unaccepted input"
        capture.submitTyped()
        XCTAssertEqual(capture.pendingCount, 32)
        XCTAssertEqual(capture.typed, "Unaccepted input")
        capture.clear()
        await inference.resumeFirstRequest()
        XCTAssertEqual(capture.pendingCount, 0)
    }

    private func span(_ text: String, range: Range<Int64>, final: Bool = false) -> SpeechSpan {
        SpeechSpan(
            range: CMTimeRange(start: CMTime(value: range.lowerBound, timescale: 1),
                               end: CMTime(value: range.upperBound, timescale: 1)),
            finalizationTime: final ? CMTime(value: range.upperBound, timescale: 1) : .zero,
            text: text, isFinal: final
        )
    }
}

private actor PausedFirstInference: SemanticInference {
    private var paused: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?

    func waitUntilPaused() async {
        if paused != nil { return }
        await withCheckedContinuation { observer = $0 }
    }

    func resumeFirstRequest() {
        paused?.resume()
        paused = nil
    }

    func propose(_ request: SemanticRequest) async throws -> SemanticPlan {
        if request.fresh.first?.text == "First document" {
            await withCheckedContinuation { continuation in
                paused = continuation
                observer?.resume()
                observer = nil
            }
        }
        let actions = request.fresh.map {
            SemanticAction(kind: .note, sourceID: $0.id, quote: $0.text, text: $0.text)
        }
        return SemanticPlan(stamp: request.stamp, actions: actions)
    }
}
