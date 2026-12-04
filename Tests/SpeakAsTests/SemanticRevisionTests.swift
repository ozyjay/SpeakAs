import XCTest
@testable import SpeakAs

final class SemanticRevisionTests: XCTestCase {
    private let presentation = RevisionPresentation(format: .bullets)!

    func testScriptedReplayKeepsIdentitiesAcrossGroupingAndLateCorrection() async throws {
        let results = try await replay(ScriptedSemanticInference(), turns: Self.turns)
        try assertCheckpoints(results)
        let grouped = results[2].document
        for format in [CaptureFormat.bullets, .prose] {
            let output = grouped.renderBuiltIn(format)
            let first = try XCTUnwrap(output.range(of: "The north door sticks"))
            let second = try XCTUnwrap(output.range(of: "The north door handle"))
            let unrelated = try XCTUnwrap(output.range(of: "Keep blue"))
            XCTAssertLessThan(first.lowerBound, second.lowerBound)
            XCTAssertLessThan(second.lowerBound, unrelated.lowerBound)
        }
        XCTAssertTrue(grouped.renderBuiltIn(.outline).contains("North door"))
        XCTAssertTrue(grouped.renderBuiltIn(.tasks).contains("North door"))
    }

    func testPairedReplayWithOnDeviceModel() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["SPEAKAS_TEST_MVP2"] == "1",
            "Set SPEAKAS_TEST_MVP2=1 to compare the two local revision engines."
        )
        let runs = Int(ProcessInfo.processInfo.environment["SPEAKAS_REPLAY_RUNS"] ?? "") ?? 1
        var baselineTimes: [Double] = []
        var candidateTimes: [Double] = []
        for _ in 0..<max(1, runs) {
            var baseline = RevisionSnapshot()
            for turn in Self.turns {
                let start = ContinuousClock.now
                baseline = try await RevisionEngine.revise(baseline, with: turn, presentation: presentation)
                baselineTimes.append(Self.seconds(since: start))
            }
            let results = try await replay(TracingSemanticInference(), turns: Self.turns) {
                candidateTimes.append($0)
            }
            try assertCheckpoints(results)
        }
        print("Typed seconds per turn — MVP1 \(Self.summary(baselineTimes)), MVP2 \(Self.summary(candidateTimes))")
        if runs >= 5 {
            let baselineP95 = Self.p95(baselineTimes.sorted())
            XCTAssertLessThanOrEqual(Self.p95(candidateTimes.sorted()), baselineP95 + max(0.5, baselineP95 * 0.2))
        }
    }

    func testAmbiguousInputIsRetainedWithoutChangingCandidates() async throws {
        let engine = SemanticRevision(inference: ScriptedSemanticInference())
        let results = try await replay(ScriptedSemanticInference(), turns: Array(Self.turns.prefix(6)))
        let document = results[5].document
        let snapshot = RevisionSnapshot(
            document: document, presentation: presentation, output: document.renderBuiltIn(.bullets)
        )
        let source = RevisionSource(id: 20, origin: .typed, text: "Make the door blue")
        let result = try await engine.revise(snapshot, session: SemanticSession(), batch: [source], presentation: presentation)
        XCTAssertEqual(result.snapshot, snapshot)
        XCTAssertEqual(result.session.deferred.map(\.source), [source])
        XCTAssertEqual(result.session.consumedThrough, 20)
        let clarification = RevisionSource(id: 21, origin: .typed, text: "The north door handle")
        let request = try result.session.request(for: [clarification], in: snapshot)
        XCTAssertEqual(request.reconsidered, [source])
        var declined = result.session
        _ = try declined.applying(SemanticPlan(stamp: request.stamp, actions: []), request: request,
                                   batch: [clarification], to: snapshot)
        let next = RevisionSource(id: 22, origin: .typed, text: clarification.text)
        XCTAssertTrue(try declined.request(for: [next], in: snapshot).reconsidered.isEmpty)
    }

    func testInvalidOrStalePlanCannotConsumeOrChangeDocument() async throws {
        let checkpoints = try await replay(ScriptedSemanticInference(), turns: [Self.turns[0]])
        let snapshot = try XCTUnwrap(checkpoints.first)
        var session = SemanticSession()
        let source = RevisionSource(id: 2, origin: .typed, text: "The north door only sticks after rain")
        let request = try session.request(for: [source], in: snapshot)
        let add = SemanticAction(kind: .note, sourceID: 2, quote: source.text, text: source.text)
        let remove = SemanticAction(kind: .retract, sourceID: 2, quote: source.text, target: 1)
        let invalid = SemanticPlan(stamp: request.stamp, actions: [add, remove])
        XCTAssertThrowsError(try session.applying(invalid, request: request, batch: [source], to: snapshot))
        XCTAssertEqual(session.consumedThrough, 0)
        session.advanceRevision()
        XCTAssertThrowsError(try session.applying(invalid, request: request, batch: [source], to: snapshot))
        XCTAssertEqual(snapshot.document.items.map(\.text), ["The north door sticks"])
    }

    func testContextRetryKeepsEvidenceAndConsumptionSurvivesUndo() async throws {
        let inference = OverflowOnce()
        let engine = SemanticRevision(inference: inference)
        let batch = [RevisionSource(id: 1, origin: .legacySegment, text: Self.turns[0])]
        let result = try await engine.revise(
            RevisionSnapshot(), session: SemanticSession(), batch: batch, presentation: presentation
        )
        let requests = await inference.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].fresh, requests[1].fresh)
        var undone = result.session
        undone.advanceRevision()
        XCTAssertThrowsError(try undone.request(for: batch, in: RevisionSnapshot()))
    }

    func testSpokenListRepairsAndRetractionPreserveTheMilkItem() async throws {
        let milk = try RevisionDocument().applying([.add(.task, "Buy some milk")])
        XCTAssertNil(RevisionEvidence.spokenItemCorrection("Actually I need to milk", items: milk.items, recentIDs: [1]))
        let initial = try milk.applying([.add(.fact, "Handsome cheese")])
        let engine = SemanticRevision(inference: LocalSemanticInference())
        let snapshot = RevisionSnapshot(
            document: initial, presentation: presentation, output: initial.renderBuiltIn(.bullets),
            recentEdit: RecentRevisionEdit(phrase: "Handsome cheese", before: milk, after: initial)
        )
        let corrected = try await engine.revise(
            snapshot, session: SemanticSession(),
            batch: [RevisionSource(id: 1, origin: .finalSpeech, text: "And some cheese I mean")],
            presentation: presentation
        )
        XCTAssertEqual(corrected.snapshot.document.items.map(\.id), [1, 2])
        XCTAssertEqual(corrected.snapshot.document.items.map(\.text), ["Buy some milk", "Some cheese"])

        let retracted = try await engine.revise(
            corrected.snapshot, session: corrected.session,
            batch: [RevisionSource(id: 2, origin: .finalSpeech, text: "Get rid of this cheese bullet points")],
            presentation: presentation
        )
        XCTAssertEqual(retracted.snapshot.document.items, milk.items)

        let specified = try await engine.revise(
            retracted.snapshot, session: retracted.session,
            batch: [RevisionSource(id: 3, origin: .finalSpeech, text: "Actually I want light milk")],
            presentation: presentation
        )
        XCTAssertEqual(specified.snapshot.document.items.map(\.id), [1])
        XCTAssertEqual(specified.snapshot.output, "• Buy some light milk")
    }

    func testGetRidOfDefersWhenSeveralItemsHaveTheSameSubject() async throws {
        let document = try RevisionDocument().applying([
            .add(.fact, "Cheese for team A"), .add(.fact, "Cheese for team B"),
        ])
        let snapshot = RevisionSnapshot(document: document, presentation: presentation, output: document.renderBuiltIn(.bullets))
        let result = try await SemanticRevision(inference: LocalSemanticInference()).revise(
            snapshot, session: SemanticSession(),
            batch: [RevisionSource(id: 1, origin: .finalSpeech, text: "Get rid of the cheese bullet")],
            presentation: presentation
        )
        XCTAssertEqual(result.snapshot, snapshot)
        XCTAssertEqual(result.session.deferred.first?.targets, [1, 2])
    }

    private func replay(
        _ adapter: any SemanticInference, turns: [String], onTime: (Double) -> Void = { _ in }
    ) async throws -> [RevisionSnapshot] {
        var snapshot = RevisionSnapshot()
        var session = SemanticSession()
        var checkpoints: [RevisionSnapshot] = []
        let engine = SemanticRevision(inference: adapter)
        for (index, text) in turns.enumerated() {
            let start = ContinuousClock.now
            let batch = [RevisionSource(id: index + 1, origin: .typed, text: text)]
            do {
                (snapshot, session) = try await engine.revise(
                    snapshot, session: session, batch: batch, presentation: presentation
                )
            } catch {
                print("MVP2 turn \(index + 1) failed (\(text)): \(error)")
                throw error
            }
            onTime(Self.seconds(since: start))
            checkpoints.append(snapshot)
        }
        return checkpoints
    }

    private func assertCheckpoints(_ results: [RevisionSnapshot]) throws {
        let door = try XCTUnwrap(results.first?.document.items.first)
        let late = results[6].document.items
        let revised = try XCTUnwrap(late.first { $0.id == door.id })
        XCTAssertTrue(revised.text.localizedCaseInsensitiveContains("only sticks after rain"))
        for item in results[5].document.items where item.id != door.id {
            XCTAssertTrue(late.contains(item))
        }
        XCTAssertFalse(results[7].output.localizedCaseInsensitiveContains("keep blue"))
        XCTAssertTrue(results[7].output.localizedCaseInsensitiveContains("green for the cover"))
        XCTAssertFalse(results[8].output.localizedCaseInsensitiveContains("check the hinge"))
        XCTAssertEqual(results[2].document.items.first?.group?.lowercased(), "north door")
        XCTAssertEqual(results[2].document.items.last?.group?.lowercased(), "north door")
    }

    static let turns = [
        "The north door sticks",
        "Keep blue for the cover",
        "The north door handle is loose",
        "Priya should check the hinge by Tuesday",
        "The south door closes slowly",
        "The window faces the courtyard",
        "The north door only sticks after rain",
        "Use green instead of blue",
        "Remove the task to check the hinge",
    ]

    private static func seconds(since start: ContinuousClock.Instant) -> Double {
        let parts = start.duration(to: .now).components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    private static func summary(_ values: [Double]) -> String {
        let sorted = values.sorted()
        return String(format: "median %.3f, p95 %.3f", sorted[sorted.count / 2], p95(sorted))
    }

    private static func p95(_ sorted: [Double]) -> Double {
        sorted[max(0, Int((Double(sorted.count) * 0.95).rounded(.up)) - 1)]
    }
}

private struct ScriptedSemanticInference: SemanticInference {
    func propose(_ request: SemanticRequest) async throws -> SemanticPlan {
        let actions = request.fresh.flatMap { source -> [SemanticAction] in
            let id = source.id
            let quote = source.text
            switch id {
            case 3:
                return [
                    SemanticAction(kind: .note, sourceID: id, quote: quote, text: quote, group: "North door"),
                    SemanticAction(kind: .group, sourceID: id, quote: "The north door", target: 1, group: "North door"),
                ]
            case 4:
                return [SemanticAction(kind: .task, sourceID: id, quote: quote, text: quote)]
            case 7:
                return [SemanticAction(kind: .revise, sourceID: id, quote: quote, target: 1,
                                       old: "sticks", text: "only sticks after rain")]
            case 8:
                return [SemanticAction(kind: .revise, sourceID: id, quote: quote, target: 2, old: "blue", text: "green")]
            case 9:
                return [SemanticAction(kind: .retract, sourceID: id, quote: quote, target: 4)]
            case 20:
                return [SemanticAction(kind: .deferInput, sourceID: id, quote: quote)]
            default:
                return [SemanticAction(kind: .note, sourceID: id, quote: quote, text: quote)]
            }
        }
        return SemanticPlan(stamp: request.stamp, actions: actions)
    }
}

private actor OverflowOnce: SemanticInference {
    var requests: [SemanticRequest] = []

    func propose(_ request: SemanticRequest) async throws -> SemanticPlan {
        requests.append(request)
        if requests.count == 1 { throw SemanticError.contextOverflow }
        return try await ScriptedSemanticInference().propose(request)
    }
}

struct TracingSemanticInference: SemanticInference {
    func propose(_ request: SemanticRequest) async throws -> SemanticPlan {
        let plan = try await LocalSemanticInference().propose(request)
        if ProcessInfo.processInfo.environment["SPEAKAS_TRACE_REPLAY"] == "1" {
            print("Fixture source \(request.fresh.map(\.id)): \(plan.actions)")
        }
        return plan
    }
}
