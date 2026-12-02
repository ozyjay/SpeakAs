import XCTest
@testable import SpeakAs

final class TypedRevisionIntegrationTests: XCTestCase {
    func testLiveShoppingListCorrectionSurvivesAdditionAndQuestion() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["SPEAKAS_TEST_MODEL"] == "1",
            "Set SPEAKAS_TEST_MODEL=1 to replay the live dictation transcript."
        )
        let bullets = try XCTUnwrap(RevisionPresentation(format: .bullets))
        // These are the four segment boundaries from the 2 December live test.
        let initial = try await RevisionEngine.revise(RevisionSnapshot(), with: "Buy some milk", presentation: bullets)
        let originalMilk = try XCTUnwrap(initial.document.items.first { $0.text.localizedCaseInsensitiveContains("milk") })
        XCTAssertEqual(initial.document.items.count, 1)

        let corrected = try await RevisionEngine.revise(initial, with: "Actually make that light milk", presentation: bullets)
        let milk = try XCTUnwrap(corrected.document.items.first { $0.id == originalMilk.id })
        XCTAssertTrue(milk.text.localizedCaseInsensitiveContains("light milk"), corrected.output)
        XCTAssertEqual(corrected.document.items.count, 1, corrected.output)

        let shopping = try await RevisionEngine.revise(corrected, with: "Buy some chocolate", presentation: bullets)
        XCTAssertTrue(shopping.document.items.contains(milk), shopping.output)
        XCTAssertEqual(shopping.document.items.count, 2, shopping.output)
        XCTAssertEqual(shopping.document.items.filter {
            $0.id != milk.id && $0.text.localizedCaseInsensitiveContains("chocolate")
        }.count, 1, shopping.output)

        let afterQuestion = try await RevisionEngine.revise(shopping, with: "What happened to the milk", presentation: bullets)
        XCTAssertEqual(afterQuestion, shopping, afterQuestion.output)
    }

    func testRepeatingTheCookiesRequestKeepsOneItem() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["SPEAKAS_TEST_MODEL"] == "1",
            "Set SPEAKAS_TEST_MODEL=1 to run the local typed revision test."
        )
        let bullets = try XCTUnwrap(RevisionPresentation(format: .bullets))
        let first = try await RevisionEngine.revise(
            RevisionSnapshot(), with: "Buy light milk and some cookies.", presentation: bullets
        )
        let revised = try await RevisionEngine.revise(
            first, with: "And some cookies as well.", presentation: bullets
        )
        XCTAssertTrue(revised.output.lowercased().contains("light milk"))
        XCTAssertEqual(revised.output.lowercased().split(separator: "\n").filter { $0.contains("cookies") }.count, 1)
    }

    func testTypedCorrectionsAndExplicitRemoval() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["SPEAKAS_TEST_MODEL"] == "1",
            "Set SPEAKAS_TEST_MODEL=1 to run the local typed revision test."
        )

        let bullets = try XCTUnwrap(RevisionPresentation(format: .bullets))
        let first = try await RevisionEngine.revise(
            RevisionSnapshot(), with: "Launch Monday, use blue, support dark mode.", presentation: bullets
        )
        print("First revision:\n\(first.output)")
        let darkMode = try XCTUnwrap(first.document.items.first { $0.text.lowercased().contains("dark mode") })
        XCTAssertEqual(first.document.items.count, 3)

        let corrected = try await RevisionEngine.revise(
            first, with: "Actually Wednesday, green instead, add offline support.", presentation: bullets
        )
        print("Second revision:\n\(corrected.output)")
        let revised = corrected.output.lowercased()
        for term in ["wednesday", "green", "dark mode", "offline"] {
            XCTAssertTrue(revised.contains(term), "The revision missed \(term)")
        }
        XCTAssertFalse(revised.contains("monday"))
        XCTAssertFalse(revised.contains("blue"))
        XCTAssertTrue(corrected.document.items.contains(darkMode))

        let final = try await RevisionEngine.revise(
            corrected, with: "Please remove the dark mode requirement.", presentation: bullets
        )
        XCTAssertEqual(final.document.items, corrected.document.items.filter { $0.id != darkMode.id })
        XCTAssertFalse(final.output.lowercased().contains("dark mode"))
    }

    func testCustomLayoutKeepsAnEditableDocument() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["SPEAKAS_TEST_MODEL"] == "1",
            "Set SPEAKAS_TEST_MODEL=1 to run the local typed revision test."
        )

        let custom = try XCTUnwrap(RevisionPresentation(format: .custom, custom: "Use a numbered list."))
        let first = try await RevisionEngine.revise(
            RevisionSnapshot(), with: "Launch Monday. Support dark mode.", presentation: custom
        )
        XCTAssertTrue(first.output.lowercased().contains("monday"))
        XCTAssertTrue(first.output.lowercased().contains("dark mode"))
        XCTAssertTrue(first.output.contains("1."))

        let darkMode = try XCTUnwrap(first.document.items.first { $0.text.lowercased().contains("dark mode") })
        let prose = try XCTUnwrap(RevisionPresentation(format: .prose))
        let corrected = try await RevisionEngine.revise(
            first, with: "Move the launch to Wednesday.", presentation: prose
        )
        XCTAssertTrue(corrected.document.items.contains(darkMode))
        XCTAssertTrue(corrected.output.lowercased().contains("wednesday"))
        XCTAssertFalse(corrected.output.lowercased().contains("monday"))
    }
}
