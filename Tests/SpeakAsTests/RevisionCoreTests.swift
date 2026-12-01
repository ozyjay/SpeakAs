import CoreFoundation
import XCTest
@testable import SpeakAs

final class RevisionCoreTests: XCTestCase {
    func testBuiltInFormatsAreAvailableWithoutCustomInstructions() {
        for format in CaptureFormat.allCases where format != .custom {
            XCTAssertNotNil(RevisionPresentation(format: format))
        }
    }

    func testCustomFormatRequiresNonWhitespaceInstructions() {
        XCTAssertNil(RevisionPresentation(format: .custom, custom: "  \n"))
        XCTAssertEqual(
            RevisionPresentation(format: .custom, custom: "  Markdown table  ")?.custom,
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

    func testUndoRestoresBothTheDocumentAndItsRenderedOutput() throws {
        let initial = try RevisionDocument().applying([.add(.fact, "Launch on Monday")])
        let updated = try initial.applying([.update(id: 1, text: "Launch on Wednesday")])
        let previous = RevisionSnapshot(document: initial, output: initial.renderBuiltIn(.bullets))
        let next = RevisionSnapshot(document: updated, output: updated.renderBuiltIn(.bullets))
        var history = RevisionHistory()
        XCTAssertFalse(history.record(previous: previous, next: previous))
        XCTAssertTrue(history.record(previous: previous, next: next))
        XCTAssertEqual(history.undo(), previous)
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

    func testTargetedUpdatesPreserveUntouchedItems() throws {
        let start = try RevisionDocument().applying([
            .add(.fact, "Launch on Monday"),
            .add(.fact, "Use blue"),
            .add(.fact, "Support dark mode"),
        ])
        let corrected = try start.applying([
            .update(id: 1, text: "Launch on Wednesday"),
            .update(id: 2, text: "Use green"),
            .add(.fact, "Add offline support"),
        ])
        let final = try corrected.applying([.add(.task, "Ask Priya to test offline mode by Tuesday")])

        XCTAssertEqual(Array(final.items.prefix(4)), corrected.items)
        XCTAssertEqual(final.items.map(\.id), [1, 2, 3, 4, 5])
        XCTAssertEqual(final.items[2], start.items[2])
        XCTAssertEqual(try final.applying([]), final)
    }

    func testRemovalRequiresAnExplicitEditAndNewItemsGetNewIDs() throws {
        let start = try RevisionDocument().applying([.add(.fact, "Support dark mode")])
        let removed = try start.applying([.remove(id: 1)])
        XCTAssertTrue(removed.items.isEmpty)
        let next = try removed.applying([.add(.fact, "Support offline mode")])
        XCTAssertEqual(next.items.map(\.id), [2])
    }

    func testRemovalEvidenceMustComeFromTheNewPhrase() throws {
        let proposal = ProposedEdit(operation: .remove, itemID: 1, text: "Remove dark mode")
        XCTAssertThrowsError(try proposal.validated(for: "Add offline support."))
        XCTAssertEqual(try proposal.validated(for: "Please remove dark mode."), .remove(id: 1))
    }

    func testInvalidBatchesCannotPartiallyUpdateTheDocument() throws {
        let start = try RevisionDocument().applying([.add(.fact, "Support dark mode")])
        XCTAssertThrowsError(try start.applying([.remove(id: 1), .update(id: 99, text: "Unknown")]))
        XCTAssertThrowsError(try start.applying([.update(id: 1, text: "First"), .remove(id: 1)]))
        XCTAssertThrowsError(try start.applying([.update(id: 1, text: " \n ")]))
        XCTAssertThrowsError(try start.applying([.add(.fact, "New item"), .remove(id: 2)]))
        XCTAssertEqual(start.items.map(\.text), ["Support dark mode"])
    }

    func testBuiltInLayoutsKeepFactsAndTasksVisible() throws {
        let document = try RevisionDocument().applying([
            .add(.fact, "Support dark mode"),
            .add(.task, "Ask Priya to test offline mode by Tuesday"),
        ])
        XCTAssertEqual(document.renderBuiltIn(.bullets), "• Support dark mode\n• Ask Priya to test offline mode by Tuesday")
        XCTAssertEqual(document.renderBuiltIn(.prose), "Support dark mode. Ask Priya to test offline mode by Tuesday.")
        XCTAssertEqual(document.renderBuiltIn(.outline), "Notes\n  • Support dark mode\n\nAction items\n  • Ask Priya to test offline mode by Tuesday")
        XCTAssertEqual(document.renderBuiltIn(.tasks), "Action items\n[ ] Ask Priya to test offline mode by Tuesday\n\nNotes\n• Support dark mode")
    }

    func testRepeatedCookiesProduceOneLineWithoutRemovingDistinctItems() throws {
        let initial = try RevisionDocument().applying([
            .add(.task, "Buy light milk"),
            .add(.task, "And some cookies as well"),
        ])
        let repeated = try initial.applying([.add(.task, "and some cookies as well.")])
        XCTAssertEqual(repeated, initial)

        let mixedKinds = try repeated.applying([
            .add(.fact, "And some cookies as well."),
            .add(.task, "Buy chocolate cookies"),
        ])
        XCTAssertEqual(mixedKinds.renderBuiltIn(.bullets), "• Buy light milk\n• And some cookies as well\n• Buy chocolate cookies")
        XCTAssertEqual(mixedKinds.renderBuiltIn(.tasks), "Action items\n[ ] Buy light milk\n[ ] And some cookies as well\n[ ] Buy chocolate cookies")
        XCTAssertTrue(mixedKinds.items.contains(initial.items[1]))
    }

    func testUpdateToIdenticalWordingKeepsBothIDsAndRendersOneLine() throws {
        let initial = try RevisionDocument().applying([
            .add(.fact, "Buy biscuits"),
            .add(.fact, "Buy cookies"),
        ])
        let revised = try initial.applying([.update(id: 1, text: "Buy cookies")])
        XCTAssertEqual(revised.items.map(\.id), [1, 2])
        XCTAssertEqual(revised.renderBuiltIn(.bullets), "• Buy cookies")
    }
}
