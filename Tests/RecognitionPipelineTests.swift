//
//  RecognitionPipelineTests.swift
//  MemoraTests
//
//  The notebook's ink → reading → note → tasks pipeline, end to end through
//  the real NotebookEngine, store and extractor, with the OCR engine replaced
//  by a scripted one so timing can be controlled.
//
//  What is real here: PencilKit drawings, segmentation, the debounce, the
//  store, the extractor, reconciliation. What is scripted: which text the
//  "OCR" returns for a drawing, and when. Real Vision accuracy is measured
//  separately in HandwritingCorpusTests; Apple Pencil hardware behaviour can
//  only be checked on a device.
//

import XCTest
import SwiftData
import PencilKit
@testable import Memora

// MARK: - Scripted OCR

/// Returns a fixed reading per stroke count, optionally holding the first
/// reading back until released — the slow Vision pass a race needs.
private final class ScriptedOCR: HandwritingRecognizing, @unchecked Sendable {
    let engine: RecognitionEngine = .apple
    private let readings: [Int: String]
    private let lock = NSLock()
    private var _calls: [Int] = []
    private let gate: Gate?

    actor Gate {
        private var open = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        func wait() async {
            if open { return }
            await withCheckedContinuation { waiters.append($0) }
        }
        func release() {
            open = true
            waiters.forEach { $0.resume() }
            waiters.removeAll()
        }
    }

    init(readings: [Int: String], holdFirstReading: Bool = false) {
        self.readings = readings
        self.gate = holdFirstReading ? Gate() : nil
    }

    var calls: [Int] { lock.withLock { _calls } }
    func release() async { await gate?.release() }

    func isAvailable() async -> Bool { true }

    func recognize(drawing: PKDrawing, context: HandwritingRecognitionContext) async throws -> HandwritingRecognitionResult {
        let count = drawing.strokes.count
        let isFirst: Bool = lock.withLock {
            _calls.append(count)
            return _calls.count == 1
        }
        if isFirst, let gate { await gate.wait() }
        return HandwritingRecognitionResult(text: readings[count] ?? "", engine: .apple)
    }
}

// MARK: - Tests

@MainActor
final class RecognitionPipelineTests: XCTestCase {

    private var container: ModelContainer!
    private var store: NotebookStore!
    private var engine: NotebookEngine!
    private var documentID: UUID!
    private var segmentID: UUID!

    private func makeEngine(ocr: ScriptedOCR) async {
        container = PersistenceController.makeInMemoryContainer()
        store = NotebookStore(modelContainer: container)
        documentID = await store.primaryDocumentID()
        engine = NotebookEngine(
            documentID: documentID,
            store: store,
            recognition: RecognitionCoordinator(service: HandwritingRecognitionService(engines: [ocr])),
            intelligence: AIAnalysisCoordinator(client: HTTPAIClient(), store: store),
            segmentation: NoteSegmentationService(),
            settings: AppSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        )
        await engine.open()
        segmentID = engine.segmentOrder[0]
    }

    override func tearDown() {
        engine = nil; store = nil; container = nil
        super.tearDown()
    }

    /// `count` short strokes, one per ruled line — one region the segmenter keeps.
    private func ink(strokes count: Int) -> PKDrawing {
        PersistenceTests.makeDrawing(strokeCount: count)
    }

    private func notes() -> [Note] {
        (try? ModelContext(container).fetch(FetchDescriptor<Note>())) ?? []
    }

    private func taskTexts() -> [String] {
        ((try? ModelContext(container).fetch(FetchDescriptor<NoteTask>())) ?? []).map(\.text).sorted()
    }

    private func handwritingTexts() -> [String] {
        notes().filter { $0.sourceKind == .handwriting }.map(\.recognisedText)
    }

    /// Polls until `condition` holds or `timeout` passes. The debounce is a
    /// real 0.8 s, so the pipeline is waited on, not slept through.
    @discardableResult
    private func eventually(timeout: TimeInterval = 6, _ condition: () -> Bool) async -> Bool {
        let deadline = Date.now.addingTimeInterval(timeout)
        while Date.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return condition()
    }

    private func write(_ drawing: PKDrawing) {
        engine.writingBegan(inSegment: segmentID)
        engine.drawingChanged(inSegment: segmentID, drawing: drawing)
        engine.writingEnded(inSegment: segmentID, drawing: drawing)
    }

    // MARK: Write → recognise → understand

    func testWritingBecomesANoteAndItsActions() async {
        let ocr = ScriptedOCR(readings: [3: "Call Rahul tomorrow at 5 pm"])
        await makeEngine(ocr: ocr)

        write(ink(strokes: 3))

        let arrived = await eventually { self.taskTexts() == ["Call Rahul"] }
        XCTAssertTrue(arrived, "tasks: \(taskTexts()), notes: \(handwritingTexts())")
        XCTAssertEqual(handwritingTexts(), ["Call Rahul tomorrow at 5 pm"])
        let events = (try? ModelContext(container).fetch(FetchDescriptor<NoteEvent>())) ?? []
        XCTAssertEqual(events.map(\.title), ["Call Rahul"])
        XCTAssertTrue(events.allSatisfy { !$0.isInCalendar }, "Nothing reaches the calendar without a tap")
    }

    // MARK: Stale readings

    /// Regression: a slow reading of older ink must never be saved over the
    /// reading of the ink that replaced it. Before the fix, an undo during a
    /// Vision pass left the note with the text of strokes no longer on the page.
    func testAStaleReadingNeverReplacesNewerInk() async {
        let ocr = ScriptedOCR(
            readings: [3: "Buy milk tomorrow", 2: "Call Rahul tomorrow at 5 pm"],
            holdFirstReading: true
        )
        await makeEngine(ocr: ocr)

        write(ink(strokes: 3))
        let started = await eventually { ocr.calls.count == 1 }
        XCTAssertTrue(started, "The first reading never began")

        // While the 3-stroke ink is being read, the reader undoes a stroke.
        engine.drawingChanged(inSegment: segmentID, drawing: ink(strokes: 2))
        await ocr.release()

        let settled = await eventually { self.handwritingTexts() == ["Call Rahul tomorrow at 5 pm"] }
        XCTAssertTrue(settled, "Note shows \(handwritingTexts()); OCR saw \(ocr.calls)")
        // Tasks are saved a step after the note's text; wait for them.
        let tasksSettled = await eventually { self.taskTexts() == ["Call Rahul"] }
        XCTAssertTrue(tasksSettled, "Tasks: \(taskTexts())")
        XCTAssertFalse(taskTexts().contains { $0.lowercased().contains("milk") },
                       "A task from the stale reading survived: \(taskTexts())")
    }

    /// Regression: undo after a finished reading must re-read the page.
    func testUndoAfterRecognitionReadsThePageAgain() async {
        let ocr = ScriptedOCR(readings: [3: "Buy milk tomorrow", 2: "Call Rahul tomorrow at 5 pm"])
        await makeEngine(ocr: ocr)

        write(ink(strokes: 3))
        _ = await eventually { self.handwritingTexts() == ["Buy milk tomorrow"] }

        // An undo changes the drawing without a pen stroke ending.
        engine.drawingChanged(inSegment: segmentID, drawing: ink(strokes: 2))

        let reread = await eventually { self.handwritingTexts() == ["Call Rahul tomorrow at 5 pm"] }
        XCTAssertTrue(reread, "Note still shows \(handwritingTexts()) after undo")
        // Tasks follow the new reading: the undone line's task is withdrawn.
        let followed = await eventually { self.taskTexts() == ["Call Rahul"] }
        XCTAssertTrue(followed, "Tasks after undo: \(taskTexts())")
    }

    func testWritingAgainBeforeTheReadingSettlesUsesTheFinalInk() async {
        let ocr = ScriptedOCR(readings: [2: "Buy milk", 3: "Buy milk and eggs", 4: "Send the invoice to Priya"])
        await makeEngine(ocr: ocr)

        write(ink(strokes: 2))
        try? await Task.sleep(for: .milliseconds(200))
        write(ink(strokes: 3))
        try? await Task.sleep(for: .milliseconds(200))
        write(ink(strokes: 4))

        let settled = await eventually { self.handwritingTexts() == ["Send the invoice to Priya"] }
        XCTAssertTrue(settled, "\(handwritingTexts()); OCR saw \(ocr.calls)")
        let tasks = await eventually { self.taskTexts() == ["Send the invoice to Priya"] }
        XCTAssertTrue(tasks, "\(taskTexts())")
        XCTAssertFalse(ocr.calls.contains(2), "Ink still being written was read anyway: \(ocr.calls)")
    }

    // MARK: Erase, doodles, empty

    func testErasingEverythingRemovesTheNoteAndItsTasks() async {
        let ocr = ScriptedOCR(readings: [3: "Call Rahul tomorrow at 5 pm"])
        await makeEngine(ocr: ocr)

        write(ink(strokes: 3))
        _ = await eventually { self.taskTexts() == ["Call Rahul"] }

        write(PKDrawing())
        let cleared = await eventually { self.handwritingTexts().isEmpty && self.taskTexts().isEmpty }
        XCTAssertTrue(cleared, "notes: \(handwritingTexts()) tasks: \(taskTexts())")
    }

    func testADoodleBecomesNoTaskAndNoEvent() async {
        let ocr = ScriptedOCR(readings: [:])       // Vision finds no text in it
        await makeEngine(ocr: ocr)

        write(ink(strokes: 3))
        _ = await eventually { ocr.calls.count >= 1 }
        try? await Task.sleep(for: .milliseconds(500))

        XCTAssertTrue(taskTexts().isEmpty, "\(taskTexts())")
        let events = (try? ModelContext(container).fetch(FetchDescriptor<NoteEvent>())) ?? []
        XCTAssertTrue(events.isEmpty)
        XCTAssertTrue(notes().allSatisfy { $0.recognisedText.isEmpty }, "Text was invented for a doodle")
    }

    func testAnEmptyPageMakesNothing() async {
        let ocr = ScriptedOCR(readings: [:])
        await makeEngine(ocr: ocr)
        write(PKDrawing())
        try? await Task.sleep(for: .milliseconds(1500))
        XCTAssertTrue(handwritingTexts().isEmpty)
        XCTAssertTrue(ocr.calls.isEmpty, "OCR ran on an empty page")
    }

    // MARK: Persistence

    func testTheReadingSurvivesReopeningTheStore() async {
        let ocr = ScriptedOCR(readings: [3: "Dentist next Friday at 11:30 am"])
        await makeEngine(ocr: ocr)
        write(ink(strokes: 3))
        _ = await eventually {
            ((try? ModelContext(self.container).fetch(FetchDescriptor<NoteEvent>())) ?? []).count == 1
        }
        await engine.flush()

        let reopened = ModelContext(container)
        let saved = try? reopened.fetch(FetchDescriptor<Note>())
        XCTAssertEqual(saved?.filter { $0.sourceKind == .handwriting }.map(\.recognisedText),
                       ["Dentist next Friday at 11:30 am"])
        let events = try? reopened.fetch(FetchDescriptor<NoteEvent>())
        XCTAssertEqual(events?.map(\.title), ["Dentist"])
    }

    // MARK: "Add as task" offer

    private func manualMarkers() -> [MarginMarker] { engine.markers.filter { $0.kind == .manual } }

    /// Refreshes the margin and checks, in order, until true or timed out —
    /// nothing is left running after the test ends.
    private func markersEventually(timeout: TimeInterval = 9, _ condition: () -> Bool) async -> Bool {
        let deadline = Date.now.addingTimeInterval(timeout)
        while Date.now < deadline {
            await engine.refreshMarkers()
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return condition()
    }

    /// Regression: the offer used to appear after every 0.8 s pause, so it
    /// popped up four or five times while a page was still being written.
    func testTheAddAsTaskOfferWaitsUntilWritingSettles() async {
        let ocr = ScriptedOCR(readings: [3: "Weekend ideas hike museum books"])
        await makeEngine(ocr: ocr)

        write(ink(strokes: 3))
        _ = await eventually { self.handwritingTexts() == ["Weekend ideas hike museum books"] }
        await engine.refreshMarkers()
        XCTAssertTrue(manualMarkers().isEmpty, "Offered while the writing had only just paused")

        let offered = await markersEventually { !self.manualMarkers().isEmpty }
        XCTAssertTrue(offered, "Never offered once the writing settled")
        XCTAssertEqual(manualMarkers().count, 1, "Offered more than once")
    }

    func testWritingAgainCancelsAPendingOffer() async {
        let ocr = ScriptedOCR(readings: [3: "Weekend ideas hike museum books", 4: "Weekend ideas hike museum books and films"])
        await makeEngine(ocr: ocr)

        write(ink(strokes: 3))
        _ = await eventually { !self.handwritingTexts().isEmpty }
        try? await Task.sleep(for: .seconds(2))
        engine.writingBegan(inSegment: segmentID)     // pen down again before the offer
        try? await Task.sleep(for: .seconds(3.5))
        await engine.refreshMarkers()
        XCTAssertTrue(manualMarkers().isEmpty, "Offered while the reader was writing")
        engine.writingEnded(inSegment: segmentID, drawing: ink(strokes: 4))
    }

    /// Swiping the offer away keeps the writing as a task (option B).
    func testSwipingTheOfferAwayKeepsItAsATask() async {
        let ocr = ScriptedOCR(readings: [3: "Weekend ideas hike museum books"])
        await makeEngine(ocr: ocr)
        write(ink(strokes: 3))
        let offered = await markersEventually { !self.manualMarkers().isEmpty }
        guard offered, let marker = manualMarkers().first else { return XCTFail("No offer to swipe") }

        let message = await engine.swipeAway(marker)
        XCTAssertEqual(message, "Added to Tasks")
        XCTAssertTrue(manualMarkers().isEmpty, "The chip stayed after swiping")
        XCTAssertEqual(taskTexts(), ["Weekend ideas hike museum books"])

        // And it is not offered again.
        try? await Task.sleep(for: .seconds(1))
        await engine.refreshMarkers()
        XCTAssertTrue(manualMarkers().isEmpty, "The same writing was offered again")
    }

    func testSwipingADetectedDateKeepsItAsADatedTask() async {
        let ocr = ScriptedOCR(readings: [3: "Dentist next Friday at 11:30 am"])
        await makeEngine(ocr: ocr)
        write(ink(strokes: 3))
        let found = await markersEventually(timeout: 6) {
            self.engine.markers.contains { $0.kind == .event || $0.kind == .meeting }
        }
        guard found, let marker = engine.markers.first(where: { $0.kind == .event || $0.kind == .meeting }) else {
            return XCTFail("No event chip: \(engine.markers.map(\.kind))")
        }
        _ = await engine.swipeAway(marker)
        let tasks = (try? ModelContext(container).fetch(FetchDescriptor<NoteTask>())) ?? []
        XCTAssertEqual(tasks.map(\.text), ["Dentist"])
        XCTAssertNotNil(tasks.first?.dueDate, "The date was lost when the chip was swiped")
        XCTAssertFalse(engine.markers.contains { $0.id == marker.id })
    }

    // MARK: Dismissed dates

    /// Dismissing a suggested date (Home's ×, or "Not an event") must hold:
    /// reading the same line again may not offer it afresh.
    func testADismissedDateIsNotOfferedAgainWhenThePageIsReread() async {
        let ocr = ScriptedOCR(readings: [3: "Call Rahul tomorrow at 5 pm", 4: "Call Rahul tomorrow at 5 pm"])
        await makeEngine(ocr: ocr)
        write(ink(strokes: 3))
        let created = await eventually {
            ((try? ModelContext(self.container).fetch(FetchDescriptor<NoteEvent>())) ?? []).count == 1
        }
        XCTAssertTrue(created)
        let event = ((try? ModelContext(container).fetch(FetchDescriptor<NoteEvent>())) ?? [])[0]
        await store.dismissEvent(id: event.id)

        // The page changes and is read again; the line is the same.
        write(ink(strokes: 4))
        _ = await eventually { ocr.calls.contains(4) }
        try? await Task.sleep(for: .seconds(1))

        let events = (try? ModelContext(container).fetch(FetchDescriptor<NoteEvent>())) ?? []
        let offered = events.filter { !$0.isDismissed && !$0.isInCalendar }
        XCTAssertTrue(offered.isEmpty, "Re-reading offered the dismissed date again: \(events.map { ($0.title, $0.isDismissed) })")
    }

    // MARK: Many topics

    func testSeveralTopicsInOneNoteBecomeSeparateItems() async {
        let ocr = ScriptedOCR(readings: [3: """
        Call Rahul tomorrow at 5 pm
        Weekend ideas: hike, museum, books
        Submit the project before 15 October
        """])
        await makeEngine(ocr: ocr)
        write(ink(strokes: 3))
        let arrived = await eventually { self.taskTexts().count == 2 }
        XCTAssertTrue(arrived, "\(taskTexts())")
        XCTAssertEqual(taskTexts(), ["Call Rahul", "Submit the project"])
    }
}
