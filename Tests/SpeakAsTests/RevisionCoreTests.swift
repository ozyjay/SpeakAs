import CoreFoundation
import XCTest
@testable import SpeakAs

final class RevisionCoreTests: XCTestCase {
    func testStandaloneObservationsPreserveContentAndSkipFiller() {
        XCTAssertEqual(
            RevisionEvidence.standaloneObservations(in: "I see the agenda. But I don’t see the minutes."),
            ["I see the agenda.", "But I don’t see the minutes."]
        )
        XCTAssertEqual(RevisionEvidence.standaloneObservations(in: "I see"), [])
        XCTAssertNil(RevisionEvidence.standaloneObservations(in: "I see the agenda, now move the review to Friday."))
        let mixed = RevisionEvidence("I see the agenda. Move the review to Friday.")
        XCTAssertFalse(mixed.supportsCorrection(from: "I see the minutes", to: "I see the agenda"))
        XCTAssertTrue(mixed.supportsCorrection(from: "Review on Thursday", to: "Review on Friday"))
    }

    func testRecentEditContextTracksChangedIDsAndFollowsUndo() throws {
        let initial = try RevisionDocument().applying([.add(.fact, "Launch Monday"), .add(.task, "Buy milk")])
        let firstContext = try XCTUnwrap(RecentRevisionEdit(phrase: "Launch Monday and buy milk", before: .init(), after: initial))
        let previous = RevisionSnapshot(document: initial, recentEdit: firstContext)
        let revised = try initial.applying([.update(id: 2, text: "Buy light milk"), .add(.task, "Buy bread")])
        let context = try XCTUnwrap(RecentRevisionEdit(phrase: "Light milk, and buy bread", before: initial, after: revised))
        XCTAssertEqual(context.itemIDs, [2, 3])
        let removed = try initial.applying([.remove(id: 2)])
        XCTAssertNil(RecentRevisionEdit(phrase: "Remove the milk", before: initial, after: removed))

        var history = RevisionHistory()
        XCTAssertTrue(history.record(previous: previous, next: RevisionSnapshot(document: revised, recentEdit: context)))
        XCTAssertEqual(history.undo()?.recentEdit, firstContext)
    }

    func testRecentEditContextAppearsOnlyForBackwardReferences() throws {
        let document = try RevisionDocument().applying([.add(.task, "Buy milk"), .add(.task, "Buy bread")])
        let recent = try XCTUnwrap(RecentRevisionEdit(phrase: "Add milk and bread", before: .init(), after: document))
        let snapshot = RevisionSnapshot(document: document, recentEdit: recent)
        let correction = "Actually make that light milk"
        let baseline = RevisionEngine.followUpPrompt(snapshot, transcript: correction, useRecentEdit: false)
        let prompted = RevisionEngine.followUpPrompt(snapshot, transcript: correction, useRecentEdit: true)
        XCTAssertTrue(prompted.contains("Previous dictation excerpt: \"Add milk and bread\""))
        XCTAssertTrue(prompted.contains("Existing items changed in that edit: 1, 2"))
        XCTAssertFalse(baseline.contains("Previous dictation excerpt"))
        XCTAssertTrue(baseline.contains(document.modelInput))
        XCTAssertTrue(prompted.contains(document.modelInput))
        XCTAssertEqual(
            RevisionEngine.followUpPrompt(snapshot, transcript: "Buy chocolate", useRecentEdit: true),
            RevisionEngine.followUpPrompt(snapshot, transcript: "Buy chocolate", useRecentEdit: false)
        )
    }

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
        var queue = RevisionQueue<String>()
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
        let proposal = ItemRemoval(id: 1, request: "Remove dark mode")
        XCTAssertThrowsError(try proposal.validated(for: "Add offline support."))
        XCTAssertEqual(try proposal.validated(for: "Please remove dark mode."), .remove(id: 1))
    }

    func testCorrectionReplacesAUniqueSpanAndPreservesSurroundingDetails() throws {
        let document = try RevisionDocument().applying([
            .add(.task, "Inez should confirm the booking by Monday once both deposits arrive."),
            .add(.fact, "The Monday delivery moved from last Monday."),
        ])
        XCTAssertEqual(
            try RevisionEngine.correction(ItemCorrection(id: 1, oldWords: "Monday", newWords: "Thursday"), in: document),
            .update(id: 1, text: "Inez should confirm the booking by Thursday once both deposits arrive.")
        )
        XCTAssertThrowsError(
            try RevisionEngine.correction(ItemCorrection(id: 2, oldWords: "Monday", newWords: "Thursday"), in: document)
        )
    }

    func testOnlyAnExplicitRemovalOfTheRightItemIsSupported() {
        let side = RevisionItem(id: 1, kind: .fact, text: "Use the side gate.")
        let main = RevisionItem(id: 2, kind: .fact, text: "Use the main gate.")
        let request = "Remove the side gate."
        let evidence = RevisionEvidence(request)
        XCTAssertTrue(evidence.supportsRemoval(request, of: side, among: [side, main]))
        XCTAssertFalse(evidence.supportsRemoval(request, of: main, among: [side, main]))
        XCTAssertFalse(
            RevisionEvidence("Please don't remove the side gate.").supportsRemoval(
                "remove the side gate", of: side, among: [side, main]
            )
        )
    }

    func testExplicitReplacementTargetsAUniqueWholeWord() throws {
        let document = try RevisionDocument().applying([
            .add(.fact, "Launch Monday"),
            .add(.fact, "Use blue for the scene"),
            .add(.fact, "Publish the blueprint"),
        ])
        let evidence = RevisionEvidence("Move the launch to Wednesday and use green instead of blue.")
        let change = try XCTUnwrap(evidence.explicitReplacements(in: document.items).first)
        XCTAssertEqual(
            try RevisionEngine.correction(change, in: document),
            .update(id: 2, text: "Use green for the scene")
        )
        XCTAssertTrue(evidence.isReplacementEcho("Use green", of: change))
        XCTAssertFalse(evidence.isReplacementEcho("Add a green border", of: change))

        let ambiguous = try document.applying([.add(.fact, "Use blue for the banner")])
        XCTAssertTrue(evidence.explicitReplacements(in: ambiguous.items).isEmpty)
        XCTAssertTrue(RevisionEvidence("Use green instead of blue and yellow.")
            .explicitReplacements(in: document.items).isEmpty)
        let direct = RevisionEvidence("Replace blue with green.")
        XCTAssertEqual(direct.explicitReplacements(in: document.items).first?.id, 2)
    }

    func testAssignmentVocabularyCannotGroundAnUnrelatedCorrection() {
        let assignment = RevisionEvidence("One more thing, ask Priya, just test offline mode by Tuesday.")
        XCTAssertFalse(assignment.supportsCorrection(
            from: "Launch on Wednesday", to: "Test offline mode by Tuesday"
        ))
        XCTAssertFalse(assignment.supportsCorrection(from: "Launch on Wednesday", to: "Launch on Tuesday"))
        XCTAssertFalse(RevisionEvidence("Test offline mode on Wednesday.").supportsCorrection(
            from: "Launch on Wednesday", to: "Test offline mode on Wednesday"
        ))
        XCTAssertTrue(RevisionEvidence("Move the launch to Thursday.").supportsCorrection(
            from: "Launch on Wednesday", to: "Launch on Thursday"
        ))
        XCTAssertTrue(RevisionEvidence("Green instead.").supportsCorrection(from: "Use blue", to: "Use green"))
        XCTAssertFalse(RevisionEvidence("Green instead.").supportsCorrection(
            from: "Use blue", to: "Use green", allowsShortChoice: false
        ))
    }

    func testStandalonePurchaseIsEvidenceForAnAddition() {
        let purchase = RevisionEvidence("Purchase some tea")
        XCTAssertFalse(purchase.supportsCorrection(from: "Purchase coffee", to: "Purchase tea"))
        XCTAssertEqual(purchase.standalonePurchase(matching: "Purchase tea"), "Purchase some tea")
        XCTAssertNil(purchase.standalonePurchase(matching: "Purchase tea for Taylor"))
        XCTAssertNil(RevisionEvidence("Actually, purchase tea instead").standalonePurchase(matching: "Purchase tea"))
        XCTAssertTrue(RevisionEvidence("Actually make that herbal tea").supportsCorrection(
            from: "Purchase tea", to: "Purchase herbal tea"
        ))
    }

    func testInformationalQuestionsLeaveEditRequestsInTheInput() {
        XCTAssertEqual(RevisionEvidence.editableContent(in: "What happened to the tea"), "")
        XCTAssertEqual(RevisionEvidence.editableContent(in: "Can you add tea?"), "Can you add tea?")
        XCTAssertEqual(
            RevisionEvidence.editableContent(in: "What is on the list? Add tea."), "Add tea."
        )
        XCTAssertEqual(RevisionEvidence.editableContent(in: "Is the frame detachable?"), "")
        XCTAssertEqual(RevisionEvidence.editableContent(in: "What if the market gets cancelled?"), "")
        XCTAssertEqual(RevisionEvidence.editableContent(in: "If it rains, open the side entrance."),
                       "If it rains, open the side entrance.")
    }

    func testCorrectionsNeedATargetAndReplacementFromTheSameClause() {
        let pickup = RevisionEvidence("Pick up the timber offcuts from the makerspace.")
        XCTAssertFalse(pickup.supportsCorrection(from: "Pick up the cello from Cedar Music.",
                                                to: "Pick up the timber offcuts from Cedar Music."))
        XCTAssertTrue(pickup.isDirectTask("Pick up the timber offcuts from the makerspace."))
        let returns = RevisionEvidence("Return the laptop to the library.")
        XCTAssertFalse(returns.supportsCorrection(from: "Return the projector to the library.",
                                                 to: "Return the laptop to the library."))
        XCTAssertTrue(RevisionEvidence("Return the laptop to the library instead.").supportsCorrection(
            from: "Return the projector to the library.", to: "Return the laptop to the library."
        ))
        let hours = RevisionEvidence("The visitor counter still shuts at five on weekdays, but on public holidays it shuts at noon.")
        XCTAssertFalse(hours.supportsCorrection(from: "The visitor counter shuts at five on weekdays.",
                                               to: "The visitor counter shuts at noon on weekdays."))
        XCTAssertTrue(hours.supportsAddition("On public holidays it shuts at noon.", alongside: []))

        let named = RevisionEvidence("Move the visitor counter closing time to noon. Staff finish at five.")
        XCTAssertTrue(named.supportsCorrection(from: "The visitor counter shuts at five on weekdays.",
                                              to: "The visitor counter shuts at noon on weekdays."))
        let separate = RevisionEvidence("The visitor counter closes after school. The public library closes at noon.")
        XCTAssertFalse(separate.supportsCorrection(from: "The visitor counter shuts at five on weekdays.",
                                                  to: "The visitor counter shuts at noon on weekdays."))
        let reference = RevisionEvidence("Actually make that by eight.")
        XCTAssertFalse(reference.supportsCorrection(from: "Unlock the rehearsal room by seven.",
                                                   to: "Unlock the rehearsal room by eight."))
        XCTAssertTrue(reference.supportsCorrection(from: "Unlock the rehearsal room by seven.",
                                                  to: "Unlock the rehearsal room by eight.", hasReferenceTarget: true))
    }

    func testNegatedEditLeavesTheIndependentAddition() {
        XCTAssertEqual(RevisionEvidence.editableContent(in: "Don't remove the ramp entrance requirement."), "")
        XCTAssertEqual(
            RevisionEvidence.editableContent(in: "Don't remove the ramp entrance requirement. Add a sign at the bus stop."),
            "Add a sign at the bus stop."
        )
        XCTAssertEqual(RevisionEvidence.editableContent(in: "Don't remove the ramp requirement, but add a sign."),
                       "add a sign.")
        XCTAssertEqual(RevisionEvidence.editableContent(in: "Don't move the ladder until the paint dries."),
                       "Don't move the ladder until the paint dries.")
        let request = RevisionEvidence("Could you add a task to check the radios?")
        XCTAssertFalse(request.supportsCorrection(from: "Pack the first-aid kit.",
                                                 to: "Pack the first-aid kit and check the radios."))
        XCTAssertTrue(request.supportsReviewedAddition("Check the radios", quote: "check the radios"))
    }

    func testAnExplicitDaypartReplacesTheOldClockTime() throws {
        let document = try RevisionDocument().applying([
            .add(.task, "Meet the supplier by 10 am Monday after checking the quote."),
        ])
        let change = ItemCorrection(id: 1, oldWords: "Monday", newWords: "Thursday")
        XCTAssertEqual(
            try RevisionEngine.correction(
                change.completingDaypart(in: "Move the supplier meeting to Thursday evening.", document: document),
                in: document
            ),
            .update(id: 1, text: "Meet the supplier by Thursday evening after checking the quote.")
        )
        XCTAssertEqual(
            try RevisionEngine.correction(
                change.completingDaypart(in: "Move the supplier meeting to Thursday at the same time.", document: document),
                in: document
            ),
            .update(id: 1, text: "Meet the supplier by 10 am Thursday after checking the quote.")
        )
    }

    func testSubjectResolutionRequiresACorroboratedSubject() {
        let evidence = RevisionEvidence("The kiosk usually opens at nine. On Fridays it opens at noon.")
        let draft = "On Fridays it opens at noon."
        let kiosk = RevisionItem(id: 1, kind: .fact, text: "The kiosk opens at 9 am on weekdays.")
        let alternate = RevisionItem(id: 2, kind: .fact, text: "The kiosk storage room opens at seven.")
        XCTAssertEqual(evidence.resolvingSubject(in: draft, against: [kiosk]), "On Fridays the kiosk opens at noon.")
        XCTAssertEqual(evidence.resolvingSubject(in: draft, against: [kiosk, alternate]), draft)
        XCTAssertEqual(evidence.resolvingSubject(in: draft, against: []), draft)
    }

    func testHandoverEchoDoesNotSuppressASeparateAssignment() throws {
        let document = try RevisionDocument().applying([
            .add(.task, "Lena should review the venue booking on Friday."),
        ])
        let change = ItemCorrection(id: 1, oldWords: "Lena", newWords: "Sam")
        let handover = "Sam is taking over the venue booking from Lena."
        let assignment = "Ask Sam to notify the venue."
        let evidence = RevisionEvidence(handover + " " + assignment)
        XCTAssertTrue(evidence.repeatsHandover(handover, change: change, in: document))
        XCTAssertFalse(evidence.repeatsHandover(assignment, change: change, in: document))
        XCTAssertFalse(evidence.repeatsHandover(handover + " " + assignment, change: change, in: document))
    }

    func testQuantityOnlyCorrectionKeepsTheExistingSpecification() throws {
        let original = "Order sixteen blue chairs for the Canberra store. Fit rubber feet to prevent scratches."
        let document = try RevisionDocument().applying([.add(.fact, original)])
        let change = ItemCorrection(id: 1, oldWords: original, newWords: "Order eighteen blue chairs for Canberra.")
        let evidence = RevisionEvidence("Make the blue chair order eighteen for Canberra, with the same feet.")
        let revised = try RevisionEngine.correction(
            evidence.narrowingQuantityCorrection(change, in: document.items[0]), in: document
        )
        XCTAssertEqual(revised, .update(id: 1, text: original.replacingOccurrences(of: "sixteen", with: "eighteen")))

        let differentLocation = RevisionEvidence("Make the blue chair order eighteen for Hobart, with the same feet.")
        let wideChange = differentLocation.narrowingQuantityCorrection(change, in: document.items[0])
        XCTAssertEqual(wideChange.oldWords, original)
        XCTAssertNil(DictationSegments.procurementQuantity(in: "Order twenty-five chairs."))
    }

    func testLongDictationKeepsReasonsAndAttachmentsWithTheRelevantPoint() {
        let segments = DictationSegments("""
        Okay, use the back stairs because the lift is under maintenance.
        Owen should send the briefing on Friday. Include the revised timetable.
        The front office is open on Saturday.
        """)
        XCTAssertEqual(segments.completePoints, [
            "Use the back stairs because the lift is under maintenance.",
            "Owen should send the briefing on Friday. Include the revised timetable.",
            "The front office is open on Saturday.",
        ])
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
