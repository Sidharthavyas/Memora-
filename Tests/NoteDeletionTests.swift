//
//  NoteDeletionTests.swift
//  MemoraTests
//
//  Deleting a note from the Timeline.
//
//  The rule under test: a note is a region of the notebook, not a file, so
//  deleting one has to take the writing with it. If it deleted only the
//  derived record, the strokes would still be on the page and the next
//  recognition pass would bring the note straight back.
//

import XCTest
import SwiftData
import PencilKit
@testable import Memora

@MainActor
final class NoteDeletionTests: XCTestCase {

    private var container: ModelContainer!
    private var store: NotebookStore!
    private var engine: NotebookEngine!
    private var documentID: UUID!

    override func setUp() async throws {
        container = PersistenceController.makeInMemoryContainer()
        store = NotebookStore(modelContainer: container)
        documentID = await store.primaryDocumentID()
        engine = NotebookEngine(
            documentID: documentID,
            store: store,
            recognition: RecognitionCoordinator(),
            intelligence: AIAnalysisCoordinator(client: HTTPAIClient(), store: store),
            segmentation: NoteSegmentationService(),
            settings: AppSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        )
        await engine.open()
    }

    override func tearDown() {
        engine = nil
        store = nil
        container = nil
        documentID = nil
    }

    private func location(
        segmentID: UUID,
        offsetY: CGFloat,
        height: CGFloat
    ) -> NotebookLocation {
        NotebookLocation(
            documentID: documentID,
            segmentID: segmentID,
            offsetY: offsetY,
            height: height
        )
    }

    func testDeletingANoteErasesItsInkAndLeavesItsNeighboursAlone() async {
        let segmentID = engine.segmentOrder[0]
        // Three strokes, one per band: y ≈ 200, 260, 320.
        engine.drawingChanged(inSegment: segmentID, drawing: PersistenceTests.makeDrawing(strokeCount: 3))
        await engine.flush()

        let noteID = await store.upsertNote(
            documentID: documentID,
            location: location(segmentID: segmentID, offsetY: 180, height: 40),
            recognisedText: "Email Priya the revised deck",
            displayPage: 1
        )!

        let deleted = await engine.deleteNote(noteID)
        XCTAssertTrue(deleted)

        let snapshot = await store.noteDescriptor(id: noteID)
        XCTAssertNil(snapshot)

        // Only the stroke inside the note's band went.
        XCTAssertEqual(engine.segment(withID: segmentID)?.drawing.strokes.count, 2)

        // And that is what is on disk, not just in memory.
        let data = await store.loadDrawingData(segmentID: segmentID)
        XCTAssertEqual(DrawingCodec.decode(data).strokes.count, 2)
    }

    func testAStrokeThatMerelyPassesThroughIsNotTakenWithTheNote() async {
        let segmentID = engine.segmentOrder[0]
        // One stroke, centred at y ≈ 200.
        engine.drawingChanged(inSegment: segmentID, drawing: PersistenceTests.makeDrawing(strokeCount: 1))
        await engine.flush()

        // A note whose band sits below that stroke's middle.
        let noteID = await store.upsertNote(
            documentID: documentID,
            location: location(segmentID: segmentID, offsetY: 400, height: 60),
            recognisedText: "Something else entirely",
            displayPage: 1
        )!

        _ = await engine.deleteNote(noteID)

        XCTAssertEqual(engine.segment(withID: segmentID)?.drawing.strokes.count, 1)
    }

    func testDeletingATypedNoteClearsThatSegmentsText() async {
        let segmentID = engine.segmentOrder[0]
        engine.typedTextChanged(inSegment: segmentID, text: "buy tickets", style: .default)
        await engine.flush()

        let noteID = await store.upsertNote(
            documentID: documentID,
            location: location(segmentID: segmentID, offsetY: 60, height: 80),
            recognisedText: "buy tickets",
            displayPage: 1,
            sourceKind: .typed
        )!

        let deleted = await engine.deleteNote(noteID)
        XCTAssertTrue(deleted)
        XCTAssertEqual(engine.segment(withID: segmentID)?.typedText, "")
    }

    func testDeletingANoteTakesItsTasksDatesAndGlyphsWithIt() async {
        let segmentID = engine.segmentOrder[0]
        let text = "Call Priya tomorrow"
        let noteID = await store.upsertNote(
            documentID: documentID,
            location: location(segmentID: segmentID, offsetY: 300, height: 60),
            recognisedText: text,
            displayPage: 1
        )!
        await store.applyLocalExtraction(NoteItemExtractor.extract(from: text), to: noteID)

        let context = ModelContext(container)
        XCTAssertEqual(try! context.fetch(FetchDescriptor<NoteTask>()).count, 1)

        _ = await engine.deleteNote(noteID)

        let after = ModelContext(container)
        XCTAssertTrue(try! after.fetch(FetchDescriptor<Note>()).isEmpty)
        XCTAssertTrue(try! after.fetch(FetchDescriptor<NoteTask>()).isEmpty)
        XCTAssertTrue(try! after.fetch(FetchDescriptor<MarginDetection>()).isEmpty)
        XCTAssertTrue(engine.markers.isEmpty)
    }

    func testDeletingANoteThatIsAlreadyGoneIsHarmless() async {
        let deleted = await engine.deleteNote(UUID())
        XCTAssertFalse(deleted)
    }
}
