import Foundation
import XCTest
@testable import SpeakAs

@MainActor
final class LiveInsertionTests: XCTestCase {
    func testRevisionsReplaceOnlyTheManagedUTF16Range() async throws {
        let field = TestInsertionTarget("Before 😀old after", at: 9, length: 3)
        let target = try XCTUnwrap(ManagedTarget(target: field))

        XCTAssertTrue(target.replace(with: "💡 Update"))
        XCTAssertEqual(field.value, "Before 😀💡 Update after")
        XCTAssertTrue(target.replace(with: "Short"))
        XCTAssertEqual(field.value, "Before 😀Short after")
        XCTAssertEqual(field.rangeWrites.map(\.length), [3, 9])
    }

    func testInsertingAtACaretAndClearingTheManagedTextKeepsItsPosition() async throws {
        let field = TestInsertionTarget("Before | after", at: 7)
        let target = try XCTUnwrap(ManagedTarget(target: field))

        XCTAssertTrue(target.replace(with: "First"))
        XCTAssertEqual(field.value, "Before First| after")
        XCTAssertTrue(target.replace(with: ""))
        XCTAssertEqual(field.value, "Before | after")
        XCTAssertTrue(target.replace(with: "New"))
        XCTAssertEqual(field.value, "Before New| after")
        XCTAssertEqual(field.rangeWrites.map(\.length), [0, 5, 0])
    }

    func testPinFailsForMissingTextOrInvalidSelection() async {
        let field = TestInsertionTarget("A😀B", at: 0)
        for range in [
            CFRange(location: -1, length: 0),
            CFRange(location: 4, length: 1),
            CFRange(location: 1, length: 1),
            CFRange(location: 2, length: 0),
        ] {
            field.selection = range
            XCTAssertNil(ManagedTarget(target: field))
        }
        field.selection = nil
        XCTAssertNil(ManagedTarget(target: field))
        field.selection = CFRange(location: 0, length: 0)
        field.value = nil
        XCTAssertNil(ManagedTarget(target: field))
    }

    func testExternalEditStopsInsertionEvenIfTheTextLooksTheSame() async throws {
        let field = TestInsertionTarget("café", at: 4)
        let target = try XCTUnwrap(ManagedTarget(target: field))
        field.value = "cafe\u{301}"
        XCTAssertEqual(field.value, "café", "Swift equality treats the different UTF-16 forms as equal.")

        XCTAssertFalse(target.replace(with: "Next"))
        field.value = "café"
        XCTAssertFalse(target.replace(with: "Still blocked"))
        XCTAssertTrue(field.rangeWrites.isEmpty)
        XCTAssertTrue(field.textWrites.isEmpty)
    }

    func testUnwritableAttributesAndRejectedSelectionNeverWriteText() async throws {
        let unwritable = TestInsertionTarget("Keep", at: 0)
        unwritable.canReplaceSelection = false
        let first = try XCTUnwrap(ManagedTarget(target: unwritable))
        XCTAssertFalse(first.replace(with: "Next"))
        XCTAssertTrue(unwritable.rangeWrites.isEmpty)
        XCTAssertTrue(unwritable.textWrites.isEmpty)

        let rejectsSelection = TestInsertionTarget("Keep", at: 0)
        rejectsSelection.acceptsSelection = false
        let second = try XCTUnwrap(ManagedTarget(target: rejectsSelection))
        XCTAssertFalse(second.replace(with: "Next"))
        XCTAssertEqual(rejectsSelection.rangeWrites.count, 1)
        XCTAssertTrue(rejectsSelection.textWrites.isEmpty)
    }

    func testIncorrectSelectionReadbackPreventsTextWrite() async throws {
        let field = TestInsertionTarget("Keep", at: 0)
        let target = try XCTUnwrap(ManagedTarget(target: field))
        field.afterSelectionWrite = { field in field.selection = CFRange(location: 1, length: 0) }

        XCTAssertFalse(target.replace(with: "Next"))
        XCTAssertEqual(field.value, "Keep")
        XCTAssertTrue(field.textWrites.isEmpty)
    }

    func testFocusOrValueChangeWhileReselectingPreventsTextWrite() async throws {
        let losesFocus = TestInsertionTarget("Keep", at: 0)
        losesFocus.afterSelectionWrite = { field in field.isFocused = false }
        let first = try XCTUnwrap(ManagedTarget(target: losesFocus))
        XCTAssertFalse(first.replace(with: "Next"))
        XCTAssertTrue(losesFocus.textWrites.isEmpty)

        let externallyEdited = TestInsertionTarget("Keep", at: 0)
        externallyEdited.afterSelectionWrite = { field in field.value = "User edit" }
        let second = try XCTUnwrap(ManagedTarget(target: externallyEdited))
        XCTAssertFalse(second.replace(with: "Next"))
        XCTAssertEqual(externallyEdited.value, "User edit")
        XCTAssertTrue(externallyEdited.textWrites.isEmpty)
    }

    func testFailedWriteOrIncorrectReadbackPermanentlyDisablesTarget() async throws {
        let rejectsText = TestInsertionTarget("Keep", at: 0)
        rejectsText.acceptsText = false
        let first = try XCTUnwrap(ManagedTarget(target: rejectsText))
        XCTAssertFalse(first.replace(with: "Next"))
        rejectsText.acceptsText = true
        XCTAssertFalse(first.replace(with: "Still blocked"))
        XCTAssertEqual(rejectsText.textWrites, ["Next"])

        let wrongReadback = TestInsertionTarget("Keep", at: 0)
        wrongReadback.textReadback = "Unexpected"
        let second = try XCTUnwrap(ManagedTarget(target: wrongReadback))
        XCTAssertFalse(second.replace(with: "Next"))
        XCTAssertEqual(wrongReadback.value, "Unexpected")
        wrongReadback.value = "Keep"
        XCTAssertFalse(second.replace(with: "Still blocked"))
        XCTAssertEqual(wrongReadback.textWrites, ["Next"])
    }

    func testLostFocusStopsTheSessionAndKeepsNewOutputAvailableForCopy() async {
        let field = TestInsertionTarget("Before | after", at: 7)
        let capture = Capture()
        capture.liveInsertion = true
        capture.pinInsertionTarget { ManagedTarget(target: field) }
        capture.commitRevision(RevisionSnapshot(output: "First"))

        field.isFocused = false
        capture.commitRevision(RevisionSnapshot(output: "Second"))
        XCTAssertEqual(field.value, "Before First| after")
        XCTAssertEqual(capture.output, "Second")
        XCTAssertTrue(capture.status.contains("Use Copy"))

        field.isFocused = true
        capture.commitRevision(RevisionSnapshot(output: "Third"))
        capture.undo()
        XCTAssertEqual(capture.output, "Second")
        XCTAssertEqual(field.value, "Before First| after")
        XCTAssertEqual(field.textWrites, ["First"])
    }

    func testUndoWritesOnlyToAnActiveTargetAndOptOutDropsThePin() async {
        let field = TestInsertionTarget("Before | after", at: 7)
        let capture = Capture()
        capture.pinInsertionTarget {
            XCTFail("Insertion should never pin a target before opt-in.")
            return ManagedTarget(target: field)
        }
        capture.liveInsertion = true
        capture.pinInsertionTarget { ManagedTarget(target: field) }
        capture.commitRevision(RevisionSnapshot(output: "First"))
        capture.commitRevision(RevisionSnapshot(output: "Second"))
        capture.undo()
        XCTAssertEqual(field.value, "Before First| after")

        capture.liveInsertion = false
        capture.commitRevision(RevisionSnapshot(output: "Local only"))
        capture.undo()
        capture.liveInsertion = true
        capture.commitRevision(RevisionSnapshot(output: "Still local"))
        XCTAssertEqual(capture.output, "Still local")
        XCTAssertEqual(field.textWrites, ["First", "Second", "First"])
    }
}

@MainActor
private final class TestInsertionTarget: InsertionTarget {
    var value: String?
    var selection: CFRange?
    var isFocused = true
    var canReplaceSelection = true
    var acceptsSelection = true
    var acceptsText = true
    var afterSelectionWrite: ((TestInsertionTarget) -> Void)?
    var textReadback: String?
    private(set) var rangeWrites: [CFRange] = []
    private(set) var textWrites: [String] = []

    init(_ value: String, at location: Int, length: Int = 0) {
        self.value = value
        selection = CFRange(location: location, length: length)
    }

    func select(_ range: CFRange) -> Bool {
        rangeWrites.append(range)
        guard acceptsSelection else { return false }
        selection = range
        afterSelectionWrite?(self)
        return true
    }

    func replaceSelection(with text: String) -> Bool {
        textWrites.append(text)
        guard acceptsText, let value, let selection else { return false }
        let range = NSRange(location: selection.location, length: selection.length)
        self.value = textReadback ?? (value as NSString).replacingCharacters(in: range, with: text)
        self.selection = CFRange(location: selection.location + text.utf16.count, length: 0)
        return true
    }
}
