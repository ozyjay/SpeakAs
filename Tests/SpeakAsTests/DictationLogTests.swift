import Foundation
import XCTest
@testable import SpeakAs

final class DictationLogTests: XCTestCase {
    func testLogAppendsTimestampedSpeechToAPrivateFile() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? manager.removeItem(at: directory) }
        let file = directory.appending(path: "Dictation.log")
        let log = DictationLog(file: file)

        let document = UUID()
        let text = "Second\nsegment"
        try log.appendInput(
            RevisionSource(id: 1, origin: .legacySegment, text: "First recognised segment"),
            document: document, at: Date(timeIntervalSince1970: 0)
        )
        try log.appendInput(
            RevisionSource(id: 2, origin: .finalSpeech, text: text),
            document: document, at: Date(timeIntervalSince1970: 1)
        )
        let records = try readLog(file)
        XCTAssertEqual(records.map(\.timestamp), ["1970-01-01T00:00:00Z", "1970-01-01T00:00:01Z"])
        XCTAssertEqual(records.map { $0.fields["sourceID"] as? Int }, [1, 2])
        XCTAssertEqual(records.map { $0.fields["origin"] as? String }, ["legacySegment", "finalSpeech"])
        XCTAssertEqual(records.last?.fields["text"] as? String, text)
        XCTAssertEqual(records.last?.fields["document"] as? String, document.uuidString)
        XCTAssertEqual(try manager.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try manager.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int, 0o700)
    }

    @MainActor
    func testCaptureLogsThePublishedStateAndCorrelatesRetryWithItsOriginalSource() async throws {
        let name = "DictationLogTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "Dictation.log")
        let capture = Capture(defaults: defaults, inference: LogTestInference(), dictationLog: DictationLog(file: file))
        capture.preferMVP2 = true

        for text in ["Buy some milk", "What is the status?", "Make that lighter", "Rejected draft"] {
            capture.typed = text
            capture.submitTyped()
            try await waitForRevision(capture)
        }
        capture.typed = "Waiting behind the failure"
        capture.submitTyped()
        capture.retry()
        try await waitForRevision(capture)
        capture.undo()
        capture.clear()

        let records = try readLog(file).map(\.fields)
        let inputs = records.filter { $0["event"] as? String == "input" }
        let states = records.filter { $0["event"] as? String == "state" }
        XCTAssertEqual(inputs.compactMap { $0["sourceID"] as? Int }, [1, 2, 3, 4, 5])
        XCTAssertTrue(inputs.allSatisfy { $0["origin"] as? String == "typed" && $0["text"] == nil })
        XCTAssertEqual(states.compactMap { $0["outcome"] as? String },
                       ["committed", "unchanged", "deferred", "failed", "queued", "retry", "failed", "undo", "clear"])
        XCTAssertEqual(Set(records.compactMap { $0["document"] as? String }).count, 1)
        XCTAssertTrue(states.allSatisfy { $0["engine"] as? String == "MVP2" })

        let committed = try XCTUnwrap(states.first)
        XCTAssertEqual(committed["sourceIDs"] as? [Int], [1])
        XCTAssertEqual(committed["output"] as? String, "• Buy some milk")
        let items = try XCTUnwrap(committed["items"] as? [[String: Any]])
        XCTAssertEqual(items.first?["id"] as? Int, 1)
        XCTAssertEqual(items.first?["evidenceIDs"] as? [Int], [1])
        let deferred = try XCTUnwrap(states.first { $0["outcome"] as? String == "deferred" })
        XCTAssertEqual((deferred["deferred"] as? [[String: Any]])?.first?["sourceID"] as? Int, 3)
        let failures = states.filter { $0["outcome"] as? String == "failed" }
        XCTAssertEqual(failures.compactMap { $0["pendingSourceIDs"] as? [Int] }, [[3, 4], [3, 4, 5]])
        let queued = try XCTUnwrap(states.first { $0["outcome"] as? String == "queued" })
        XCTAssertEqual(queued["sourceIDs"] as? [Int], [5])
        XCTAssertEqual(queued["pendingSourceIDs"] as? [Int], [3, 4, 5])
        for state in failures {
            XCTAssertEqual(state["sourceIDs"] as? [Int], [4])
            XCTAssertEqual(state["output"] as? String, "• Buy some milk")
            XCTAssertEqual(state["error"] as? String, RevisionError.invalidEdit.localizedDescription)
        }
        XCTAssertEqual(states.last?["output"] as? String, "")
        XCTAssertEqual(states.last?["pendingSourceIDs"] as? [Int], [])
    }

    @MainActor
    private func waitForRevision(_ capture: Capture) async throws {
        for _ in 0..<100 where capture.processing { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(capture.processing)
    }

    private func readLog(_ file: URL) throws -> [(timestamp: String, fields: [String: Any])] {
        try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map { line in
            let parts = line.split(separator: "\t", maxSplits: 1)
            let json = try XCTUnwrap(parts.dropFirst().first)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            return (String(parts[0]), fields)
        }
    }
}

private struct LogTestInference: SemanticInference {
    func propose(_ request: SemanticRequest) async throws -> SemanticPlan {
        let actions = try request.fresh.map { source in
            switch source.id {
            case 1:
                SemanticAction(kind: .task, sourceID: source.id, quote: source.text, text: source.text)
            case 3:
                SemanticAction(kind: .deferInput, sourceID: source.id, quote: source.text)
            default:
                throw RevisionError.invalidEdit
            }
        }
        return SemanticPlan(stamp: request.stamp, actions: actions)
    }
}
