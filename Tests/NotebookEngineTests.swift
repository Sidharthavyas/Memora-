//
//  NotebookEngineTests.swift
//  MemoraTests
//
//  The infinite notebook, and the two navigation promises that depend on it.
//

import XCTest
import SwiftData
import PencilKit
@testable import Memora

@MainActor
final class NotebookEngineTests: XCTestCase {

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
    }

    // MARK: - Opening

    func testOpeningANewNotebookLaysDownTheInitialRunway() {
        XCTAssertGreaterThanOrEqual(engine.segmentOrder.count, NotebookGeometry.initialSegmentCount)
    }

    func testContentHeightMatchesThePageCount() {
        XCTAssertEqual(
            engine.contentHeight,
            NotebookGeometry.contentHeight(segmentCount: engine.segmentOrder.count)
        )
    }

    // MARK: - Extension

    func testNotebookExtendsWhenTheViewportApproachesTheEnd() async {
        let before = engine.segmentOrder.count
        let end = engine.contentHeight

        // Scrolled to the very bottom.
        engine.viewportDidChange(visible: (end - 900)...end, viewportHeight: 900)
        await engine.ensureTrailingRunway()

        XCTAssertGreaterThan(engine.segmentOrder.count, before)
    }

    func testExtensionOnlyEverAppends() async {
        let before = engine.segmentOrder

        _ = await engine.extendNotebook()
        _ = await engine.extendNotebook()

        let after = engine.segmentOrder
        // Every previous identity is still present, in the same order, at the
        // same position. This is the property that makes every stored note
        // address permanently valid.
        XCTAssertEqual(Array(after.prefix(before.count)), before)
        XCTAssertGreaterThan(after.count, before.count)
    }

    func testExtendingDoesNotMoveExistingContent() async {
        let segments = engine.segmentOrder
        let location = NotebookLocation(
            documentID: documentID,
            segmentID: segments[1],
            offsetY: 500
        )
        let before = engine.globalY(for: location)

        _ = await engine.extendNotebook()
        _ = await engine.extendNotebook()

        // Same address, same place on the page — the notebook grew downwards
        // underneath the user without shifting a single existing stroke.
        XCTAssertEqual(engine.globalY(for: location), before)
    }

    func testNotebookHasNoUpperBound() async {
        // Not "a very large canvas" — extension is unbounded and cheap. Ten
        // rounds is a sample, not a limit.
        let start = engine.segmentOrder.count
        for _ in 0..<10 {
            _ = await engine.extendNotebook()
        }
        XCTAssertEqual(
            engine.segmentOrder.count,
            start + 10 * NotebookGeometry.extensionBatchSize
        )
    }

    // MARK: - Continue writing

    func testContinueWritingFailsHonestlyOnAFreshNotebook() async {
        // Nothing has been written, so there is nothing to continue. Returning
        // false lets the UI say so instead of scrolling to the top and
        // pretending it worked.
        let restored = await engine.requestContinueWriting()
        XCTAssertFalse(restored)
    }

    func testContinueWritingRestoresTheRecordedWritingPosition() async {
        let segments = engine.segmentOrder
        let location = NotebookLocation(
            documentID: documentID,
            segmentID: segments[2],
            offsetY: 1400,
            height: 200
        )
        await store.recordLastWritingLocation(documentID: documentID, location: location, at: .now)

        let restored = await engine.requestContinueWriting()

        XCTAssertTrue(restored)
        let jump = engine.consumeJump()
        XCTAssertNotNil(jump)
        XCTAssertEqual(
            jump?.globalY,
            NotebookGeometry.segmentTop(index: 2) + 1400
        )
    }

    func testContinueWritingStillWorksAfterTheNotebookHasGrown() async {
        let segments = engine.segmentOrder
        let location = NotebookLocation(
            documentID: documentID,
            segmentID: segments[1],
            offsetY: 800
        )
        await store.recordLastWritingLocation(documentID: documentID, location: location, at: .now)

        for _ in 0..<5 { _ = await engine.extendNotebook() }

        _ = await engine.requestContinueWriting()
        let jump = engine.consumeJump()

        XCTAssertEqual(jump?.globalY, NotebookGeometry.segmentTop(index: 1) + 800)
    }

    // MARK: - Go to note

    func testJumpToALocationResolvesToTheRightPlace() {
        let segments = engine.segmentOrder
        let location = NotebookLocation(
            documentID: documentID,
            segmentID: segments[2],
            offsetY: 300,
            height: 400
        )

        XCTAssertTrue(engine.requestJump(to: location, focus: true))

        let jump = engine.consumeJump()
        XCTAssertEqual(jump?.globalY, NotebookGeometry.segmentTop(index: 2) + 300)
        XCTAssertEqual(jump?.height, 400)
        // The jump asks for focus; the highlight itself belongs to the scroll
        // host, which turns it on once the scroll has actually landed. The
        // engine has nothing to highlight before then.
        XCTAssertTrue(jump?.shouldFocus ?? false)
        XCTAssertNil(engine.focusedNoteRange)

        engine.beginFocus(range: 300...700)
        XCTAssertEqual(engine.focusedNoteRange, 300...700)
    }

    func testJumpToAnUnknownSegmentIsRefusedRatherThanGuessed() {
        let location = NotebookLocation(
            documentID: documentID,
            segmentID: UUID(),
            offsetY: 500
        )

        // The honest failure. Scrolling to y=0 here would silently show the
        // user the wrong handwriting.
        XCTAssertFalse(engine.requestJump(to: location, focus: true))
        XCTAssertNil(engine.consumeJump())
    }

    func testJumpConsumesExactlyOnce() {
        let location = NotebookLocation(
            documentID: documentID,
            segmentID: engine.segmentOrder[0],
            offsetY: 100
        )
        _ = engine.requestJump(to: location, focus: false)

        XCTAssertNotNil(engine.consumeJump())
        // A pending jump that fired twice would fight the user's own scrolling.
        XCTAssertNil(engine.consumeJump())
    }

    // MARK: - Writing records position

    func testWritingRecordsTheLastWritingLocation() async {
        let segmentID = engine.segmentOrder[1]
        let drawing = PersistenceTests.makeDrawing(strokeCount: 2)

        engine.writingBegan(inSegment: segmentID)
        engine.writingEnded(inSegment: segmentID, drawing: drawing)
        await engine.flush()

        let recorded = await store.lastWritingLocation(documentID: documentID)
        XCTAssertEqual(recorded?.segmentID, segmentID)
        let writingDate = await store.lastWritingDate(documentID: documentID)
        XCTAssertNotNil(writingDate)
    }

    func testContinueWritingUsesLatestInteractionNotBottomOfOldInk() async {
        let segmentID = engine.segmentOrder[0]
        let drawing = PersistenceTests.makeDrawing(strokeCount: 5)

        // The drawing already contains content farther down the segment, but
        // the user just edited an earlier line. Continue Writing must return
        // to the interaction that actually ended, not the drawing's max Y.
        engine.writingEnded(inSegment: segmentID, drawing: drawing, interactionY: 145)
        await engine.flush()

        let recorded = await store.lastWritingLocation(documentID: documentID)
        XCTAssertEqual(recorded?.segmentID, segmentID)
        XCTAssertEqual(recorded?.offsetY ?? .nan, 145, accuracy: 0.001)
    }

    func testFlushPersistsInkSoNothingIsLostOnBackgrounding() async {
        let segmentID = engine.segmentOrder[0]
        let drawing = PersistenceTests.makeDrawing(strokeCount: 5)

        engine.writingEnded(inSegment: segmentID, drawing: drawing)
        await engine.flush()

        let stored = await store.loadDrawingData(segmentID: segmentID)
        XCTAssertNotNil(stored)
        XCTAssertEqual(DrawingCodec.decode(stored).strokes.count, 5)
    }

    func testFlushPersistsLiveInkEvenBeforeStrokeEnd() async {
        let segmentID = engine.segmentOrder[0]
        let drawing = PersistenceTests.makeDrawing(strokeCount: 3)

        engine.writingBegan(inSegment: segmentID)
        engine.drawingChanged(inSegment: segmentID, drawing: drawing)
        await engine.flush()

        let stored = await store.loadDrawingData(segmentID: segmentID)
        XCTAssertNotNil(stored)
        XCTAssertEqual(DrawingCodec.decode(stored).strokes.count, 3)
    }

    // MARK: - Scrubbing

    func testScrubbingMapsProgressOntoContentHeight() {
        engine.scrub(toProgress: 0.5)
        let jump = engine.consumeJump()
        XCTAssertNotNil(jump)
        XCTAssertEqual(jump!.globalY, engine.contentHeight * 0.5, accuracy: 1)
        XCTAssertTrue(jump!.isScrub)
    }

    func testScrubProgressIsClamped() {
        engine.scrub(toProgress: 4.2)
        let high = engine.consumeJump()
        XCTAssertLessThanOrEqual(high!.globalY, engine.contentHeight)

        engine.scrub(toProgress: -3)
        let low = engine.consumeJump()
        XCTAssertGreaterThanOrEqual(low!.globalY, 0)
    }
}
