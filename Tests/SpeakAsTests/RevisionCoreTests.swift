import CoreFoundation
import XCTest
@testable import SpeakAs

final class RevisionCoreTests: XCTestCase {
    func testBuiltInFormatsResolveInstructions() {
        for format in CaptureFormat.allCases where format != .custom {
            XCTAssertNotNil(format.resolvedInstruction(custom: ""))
        }
    }

    func testCustomFormatRequiresNonWhitespaceInstructions() {
        XCTAssertNil(CaptureFormat.custom.resolvedInstruction(custom: "  \n"))
        XCTAssertEqual(
            CaptureFormat.custom.resolvedInstruction(custom: "  Markdown table  "),
            "Markdown table"
        )
    }

    func testQueueRequeuesFailureAheadOfLaterPhrases() {
        var queue = RevisionQueue()
        queue.append("first")
        queue.append("second")

        let failed = queue.popFirst()
        XCTAssertEqual(failed, "first")
        queue.requeueFront(failed!)

        XCTAssertEqual(queue.popFirst(), "first")
        XCTAssertEqual(queue.popFirst(), "second")
        XCTAssertTrue(queue.isEmpty)
    }

    func testHistoryRecordsOnlyChangedSnapshots() {
        var history = RevisionHistory()
        XCTAssertFalse(history.record(previous: "same", next: "same"))
        XCTAssertTrue(history.record(previous: "one", next: "two"))
        XCTAssertEqual(history.undo(), "one")
        XCTAssertNil(history.undo())
    }

    func testTextReplacementUsesAccessibilityUTF16Ranges() {
        let source = "A😀B"
        XCTAssertEqual(
            TextReplacement.replacing(source, range: CFRange(location: 1, length: 2), with: "word"),
            "AwordB"
        )
        XCTAssertNil(TextReplacement.replacing(source, range: CFRange(location: 4, length: 1), with: "x"))
    }

    func testPromptKeepsInputsInNamedSections() {
        let prompt = RevisionPrompt.prompt(format: "Bullets", document: "Old", phrase: "New")
        XCTAssertTrue(prompt.contains("Format:\nBullets"))
        XCTAssertTrue(prompt.contains("Current document:\nOld"))
        XCTAssertTrue(prompt.contains("New speech:\nNew"))
    }
}
