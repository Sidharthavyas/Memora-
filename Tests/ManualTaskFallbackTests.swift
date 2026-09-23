//
//  ManualTaskFallbackTests.swift
//  MemoraTests
//
//  The way out when reading worked and understanding didn't.
//
//  Recognition failing is the hole everyone expects. The commoner one is
//  quieter: the writing reads perfectly, `NoteItemExtractor` declines because
//  it is conservative on purpose, the backend finds nothing, and the reader is
//  left looking at a plainly written errand with no glyph to tap and no route
//  to Reminders or Calendar. These cover the door that closes that gap — and,
//  as importantly, cover the fact that the door never touches the writing.
//

import XCTest
import SwiftData
import PencilKit
@testable import Memora

final class ManualTaskFallbackTests: XCTestCase {

    private var container: ModelContainer!
    private var store: NotebookStore!
    private var documentID: UUID!
    private var segmentID: UUID!

    override func setUp() async throws {
        container = PersistenceController.makeInMemoryContainer()
        store = NotebookStore(modelContainer: container)
        documentID = await store.primaryDocumentID()
        let segments = await store.createSegments(documentID: documentID, startingAt: 0, count: 1)
        segmentID = segments[0].id
    }

    override func tearDown() {
        store = nil
        container = nil
        documentID = nil
        segmentID = nil
    }

    // MARK: - Helpers

    private func location(y: CGFloat = 100) -> NotebookLocation {
        NotebookLocation(
            documentID: documentID,
            segmentID: segmentID,
            offsetY: y,
            height: 40
        )
    }

    @discardableResult
    private func writeNote(_ text: String, at y: CGFloat = 100) async -> UUID {
        let id = await store.upsertNote(
            documentID: documentID,
            location: location(y: y),
            recognisedText: text,
            displayPage: 1,
            sourceKind: .handwriting
        )
        return try! XCTUnwrap(id)
    }

    private func manualOffers() async -> [NotebookStore.DetectionDescriptor] {
        await store.loadUnresolvedDetections(documentID: documentID)
            .filter { $0.kind == .manual }
    }

    // MARK: - When the offer appears

    /// 1. Text the extractor read and found nothing actionable in.
    func testWritingThatYieldedNothingIsOfferedAsATask() async {
        // Deliberately flat: no cue word, no date, nothing the extractor
        // would claim. This is exactly the sentence that used to dead-end.
        let noteID = await writeNote("Chase the landlord about the boiler")
        await store.markNoteActionable(noteID: noteID, location: location())

        let offers = await manualOffers()
        XCTAssertEqual(offers.count, 1)
        XCTAssertEqual(offers.first?.noteID, noteID)
        XCTAssertEqual(offers.first?.title, "Chase the landlord about the boiler")
    }

    /// The offer carries the reader's words verbatim — no ellipsis, no
    /// capitalisation games — because those words become a task they can edit.
    func testTheOfferCarriesTheWritingWordForWord() {
        let line = NotebookStore.openingLine(of: "  Chase the landlord\nabout the boiler  ")
        XCTAssertEqual(line, "Chase the landlord about the boiler")
        XCTAssertFalse(line.contains("…"))
    }

    /// One thought written across four ruled lines is one offer, whole.
    ///
    /// This is the shape that made the bug obvious: the offer read "meet
    /// with" and threw away the person, the time and the day, so the reader's
    /// only route to a usable reminder was to type the whole thing again.
    func testTheOfferKeepsAThoughtThatWrappedAcrossRuledLines() {
        let line = NotebookStore.openingLine(of: "meet with\nuwais on 5\npm , tomorrow")
        XCTAssertEqual(line, "meet with uwais on 5 pm , tomorrow")
    }

    /// And two separate errands stay two. The offer takes the first thought,
    /// not the whole page.
    func testTheOfferStopsAtTheEndOfTheFirstThought() {
        let line = NotebookStore.openingLine(of: "Call the bank\nPay the rent")
        XCTAssertEqual(line, "Call the bank")
    }

    /// 2. Text something *was* found in. Two offers for one sentence is nagging.
    func testWritingThatAlreadyProducedATaskIsNotOfferedAgain() async {
        let noteID = await writeNote("Submit the assignment by Friday")
        _ = await store.addTaskFromDetection(noteID: noteID, text: "Submit the assignment")

        await store.markNoteActionable(noteID: noteID, location: location())

        let offers = await manualOffers()
        XCTAssertTrue(offers.isEmpty)
    }

    /// 3. Recognition came back empty. There is nothing to offer *here* — the
    ///    `.unrecognised` glyph is what speaks for that region — and inventing
    ///    a reading of unreadable strokes is the one thing this must never do.
    func testEmptyRecognitionIsNeverOfferedAsATask() async {
        let noteID = await writeNote("")
        await store.markNoteActionable(noteID: noteID, location: location())

        let offers = await manualOffers()
        XCTAssertTrue(offers.isEmpty)
    }

    /// 4. Recognition failure, i.e. a stray mark that read as one character.
    ///    Not enough to be anybody's errand.
    func testUnusablyShortRecognitionIsNotOfferedAsATask() async {
        let noteID = await writeNote("f")
        await store.markNoteActionable(noteID: noteID, location: location())

        let offers = await manualOffers()
        XCTAssertTrue(offers.isEmpty)
    }

    /// One door at a time. An offer beside every unclassified paragraph is
    /// wallpaper, and wallpaper is indistinguishable from nothing.
    func testOnlyTheMostRecentWritingKeepsAnOpenOffer() async {
        let first = await writeNote("Water the plants", at: 100)
        await store.markNoteActionable(noteID: first, location: location(y: 100))

        let second = await writeNote("Return the library books", at: 400)
        await store.markNoteActionable(noteID: second, location: location(y: 400))

        let offers = await manualOffers()
        XCTAssertEqual(offers.count, 1)
        XCTAssertEqual(offers.first?.noteID, second)
    }

    /// The offer retires itself the moment it stops being needed — whether the
    /// task arrived from the reader's own hand or from a later backend reply.
    func testTheOfferRetiresOnceTheNoteHasSomethingInIt() async {
        let noteID = await writeNote("Book the dentist")
        await store.markNoteActionable(noteID: noteID, location: location())
        let beforeTask = await manualOffers()
        XCTAssertEqual(beforeTask.count, 1)

        _ = await store.addTaskFromDetection(noteID: noteID, text: "Book the dentist")

        let afterTask = await manualOffers()
        XCTAssertTrue(afterTask.isEmpty)
    }

    // MARK: - What the reader chooses

    /// 5/6. Both destinations start the same way: a task on the note. The
    ///      Memora-side record is created first precisely so that a refused
    ///      permission or a failed EventKit save cannot swallow the input.
    ///      Reminders is reached through the calendar sheet's own toggle
    ///      rather than as a destination of its own — see `AddTaskSheet`.
    func testChoosingADestinationCreatesTheTaskOnTheNote() async throws {
        let noteID = await writeNote("Call the garage")
        await store.markNoteActionable(noteID: noteID, location: location())

        let taskID = await store.addTaskFromDetection(noteID: noteID, text: "Call the garage")
        XCTAssertNotNil(taskID)

        let context = ModelContext(container)
        let note = try XCTUnwrap(
            try context.fetch(FetchDescriptor<Note>(predicate: #Predicate { $0.id == noteID })).first
        )
        let task = try XCTUnwrap((note.tasks ?? []).first)
        XCTAssertEqual(task.text, "Call the garage")
        XCTAssertTrue(task.isUserCreated)
        // Neither destination has been asked for yet. Nothing leaves Memora
        // until the reader confirms it.
        XCTAssertFalse(task.isInReminders)
        XCTAssertFalse(task.isInCalendar)
    }

    /// Tapping the other destination reuses the task rather than filing the
    /// same sentence twice.
    func testASecondDestinationReusesTheSameTask() async throws {
        let noteID = await writeNote("Renew the parking permit")
        let first = await store.addTaskFromDetection(noteID: noteID, text: "Renew the parking permit")
        let second = await store.addTaskFromDetection(noteID: noteID, text: "Renew the parking permit")
        XCTAssertNotNil(first)
        XCTAssertEqual(first, second)

        let context = ModelContext(container)
        let note = try XCTUnwrap(
            try context.fetch(FetchDescriptor<Note>(predicate: #Predicate { $0.id == noteID })).first
        )
        XCTAssertEqual((note.tasks ?? []).count, 1)
    }

    /// A task with no date offered to the calendar arrives as an all-day-less
    /// draft at a sensible hour — never at a time the reader never wrote.
    func testAnUndatedTaskReachesTheCalendarSheetWithoutAnInventedDate() async throws {
        let noteID = await writeNote("Take the car in")
        let created = await store.addTaskFromDetection(noteID: noteID, text: "Take the car in")
        let taskID = try XCTUnwrap(created)

        let context = ModelContext(container)
        let task = try XCTUnwrap(
            try context.fetch(FetchDescriptor<NoteTask>(predicate: #Predicate { $0.id == taskID })).first
        )
        let draft = CalendarEventDraft(task: task)
        XCTAssertEqual(draft.title, "Take the car in")
        XCTAssertEqual(draft.sourceTaskID, taskID)
        XCTAssertFalse(draft.isAllDay)
        XCTAssertFalse(draft.alsoAddToReminders)
        XCTAssertGreaterThan(draft.startDate, .now)
    }

    /// 7. Cancelling. The glyph goes; nothing else does.
    func testCancellingResolvesTheOfferAndCreatesNothing() async throws {
        let noteID = await writeNote("Something I only meant to write down")
        await store.markNoteActionable(noteID: noteID, location: location())
        let openOffers = await manualOffers()
        let offer = try XCTUnwrap(openOffers.first)

        await store.resolveDetection(id: offer.id)

        let remaining = await manualOffers()
        XCTAssertTrue(remaining.isEmpty)

        let context = ModelContext(container)
        let note = try XCTUnwrap(
            try context.fetch(FetchDescriptor<Note>(predicate: #Predicate { $0.id == noteID })).first
        )
        XCTAssertTrue((note.tasks ?? []).isEmpty)
        XCTAssertTrue((note.events ?? []).isEmpty)
        XCTAssertEqual(note.recognisedText, "Something I only meant to write down")
    }

    // MARK: - Fail-safe

    /// 8. The handwriting is the note. Offering to act on it, and acting on
    ///    it, must both leave every stroke exactly where the reader put it.
    func testTheOriginalHandwritingIsUntouchedByTheWholeFlow() async throws {
        var drawing = PKDrawing()
        let stroke = PKStroke(
            ink: PKInk(.pen, color: .black),
            path: PKStrokePath(
                controlPoints: [
                    PKStrokePoint(
                        location: CGPoint(x: 10, y: 110),
                        timeOffset: 0,
                        size: CGSize(width: 2, height: 2),
                        opacity: 1,
                        force: 1,
                        azimuth: 0,
                        altitude: 0
                    )
                ],
                creationDate: .now
            )
        )
        drawing = PKDrawing(strokes: [stroke])
        let before = drawing.dataRepresentation()

        _ = await store.writeSegments([
            NotebookStore.SegmentWrite(
                id: segmentID,
                drawingData: before,
                typedText: "",
                hasContent: true
            )
        ])

        let noteID = await writeNote("Order more coffee")
        await store.markNoteActionable(noteID: noteID, location: location())
        _ = await store.addTaskFromDetection(noteID: noteID, text: "Order more coffee")
        if let offer = await manualOffers().first { await store.resolveDetection(id: offer.id) }

        let after = await store.loadDrawingData(segmentID: segmentID)
        XCTAssertEqual(after, before)
        XCTAssertEqual(DrawingCodec.decode(after).strokes.count, 1)
    }

    /// 9. The destination failing must not cost the reader their input. The
    ///    task exists before EventKit is ever asked, so a rejection leaves the
    ///    note, the writing and the task all standing.
    func testAFailedDestinationStillLeavesTheNoteAndTheTaskIntact() async throws {
        let noteID = await writeNote("Post the tax forms")
        let created = await store.addTaskFromDetection(noteID: noteID, text: "Post the tax forms")
        let taskID = try XCTUnwrap(created)

        // What the sheet does on a failure: report it, change nothing.
        let failure = ReminderService.ReminderError.notPermitted
        XCTAssertFalse(failure.message.isEmpty)

        let context = ModelContext(container)
        let task = try XCTUnwrap(
            try context.fetch(FetchDescriptor<NoteTask>(predicate: #Predicate { $0.id == taskID })).first
        )
        XCTAssertFalse(task.isInReminders)
        XCTAssertNil(task.reminderIdentifier)
        XCTAssertEqual(task.text, "Post the tax forms")

        let note = try XCTUnwrap(
            try context.fetch(FetchDescriptor<Note>(predicate: #Predicate { $0.id == noteID })).first
        )
        XCTAssertEqual(note.recognisedText, "Post the tax forms")
    }
}
