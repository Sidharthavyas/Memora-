//
//  NotebookPageTests.swift
//  MemoraTests
//
//  The notebook is a book of dated pages. These are the promises that makes.
//

import XCTest
import SwiftData
import PencilKit
@testable import Memora

@MainActor
final class NotebookPageTests: XCTestCase {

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

    /// Puts the viewport at the top of a page, the way the scroll host does.
    private func look(atPage index: Int, viewportHeight: CGFloat = 900) {
        let top = NotebookGeometry.segmentTop(index: index)
        engine.viewportDidChange(
            visible: top ... (top + viewportHeight),
            viewportHeight: viewportHeight
        )
    }

    // MARK: - Dating

    func testABlankPageHasNoDate() {
        // Runway is not part of any day. A notebook left alone for a week must
        // not come back with seven empty pages in it.
        XCTAssertTrue(engine.segments.allSatisfy { $0.dayStart == nil })
    }

    func testAPageIsFiledUnderTodayByItsFirstStroke() async {
        let segmentID = engine.segmentOrder[0]
        engine.writingEnded(
            inSegment: segmentID,
            drawing: PersistenceTests.makeDrawing(strokeCount: 3)
        )

        XCTAssertEqual(
            engine.segment(withID: segmentID)?.dayStart,
            DailySummary.startOfDay(for: .now)
        )
    }

    func testAPageKeepsTheDayItWasStarted() async {
        let segmentID = engine.segmentOrder[0]
        // Written yesterday, as far as the store is concerned.
        let yesterday = DailySummary.startOfDay(
            for: Calendar.current.date(byAdding: .day, value: -1, to: .now)!
        )
        await store.recordSegmentDay(segmentID: segmentID, dayStart: yesterday)
        engine.segment(withID: segmentID)?.dayStart = yesterday

        // Coming back to it today must not re-file it under today. The page
        // would move in the book while the reader was writing on it.
        engine.writingEnded(
            inSegment: segmentID,
            drawing: PersistenceTests.makeDrawing(strokeCount: 2)
        )

        XCTAssertEqual(engine.segment(withID: segmentID)?.dayStart, yesterday)
        let stored = await store.loadSegmentDescriptors(documentID: documentID)
        XCTAssertEqual(stored.first { $0.id == segmentID }?.dayStart, yesterday)
    }

    func testTheDateSurvivesReopeningTheNotebook() async {
        let segmentID = engine.segmentOrder[0]
        engine.writingEnded(
            inSegment: segmentID,
            drawing: PersistenceTests.makeDrawing(strokeCount: 3)
        )
        await engine.flush()
        // Let the fire-and-forget day write land before reading it back.
        try? await Task.sleep(for: .milliseconds(150))

        await engine.open()

        XCTAssertEqual(
            engine.segment(withID: segmentID)?.dayStart,
            DailySummary.startOfDay(for: .now)
        )
    }

    // MARK: - The page rail

    func testTheRailNamesThePageFillingTheScreen() {
        look(atPage: 1)
        XCTAssertEqual(engine.pageContext.pageIndex, 1)
        XCTAssertTrue(engine.pageContext.hasPrevious)

        look(atPage: 0)
        XCTAssertEqual(engine.pageContext.pageIndex, 0)
        XCTAssertFalse(engine.pageContext.hasPrevious)
    }

    func testAGutterUnderTheTopEdgeStillNamesThePageBeingRead() {
        // Parked so that the tail of page 1 and the gutter are at the top of
        // the screen and page 2 fills the rest of it. The rail must say page
        // 2 — naming the sliver above would contradict what is plainly on
        // screen.
        let top = NotebookGeometry.segmentBottom(index: 1) - 40
        engine.viewportDidChange(visible: top ... (top + 900), viewportHeight: 900)

        XCTAssertEqual(engine.pageContext.pageIndex, 2)
    }

    func testABlankPageOffersANewPageRatherThanACount() {
        look(atPage: 0)
        XCTAssertFalse(engine.pageContext.isDated)
        XCTAssertTrue(engine.pageContext.isOnNewPage)
        // Nothing has been written anywhere, so there is no page ahead to
        // visit — turning forward starts one.
        XCTAssertFalse(engine.pageContext.hasNextWrittenPage)
    }

    func testPagesWrittenOnTheSameDayAreCountedTogether() {
        for index in 0..<2 {
            engine.writingEnded(
                inSegment: engine.segmentOrder[index],
                drawing: PersistenceTests.makeDrawing(strokeCount: 2)
            )
        }

        look(atPage: 0)
        XCTAssertTrue(engine.pageContext.isDated)
        XCTAssertEqual(engine.pageContext.pageInDay, 1)
        XCTAssertEqual(engine.pageContext.pagesInDay, 2)
        // There is written paper ahead, so forward is a › and not a +.
        XCTAssertTrue(engine.pageContext.hasNextWrittenPage)

        look(atPage: 1)
        XCTAssertEqual(engine.pageContext.pageInDay, 2)
        XCTAssertEqual(engine.pageContext.pagesInDay, 2)
        XCTAssertFalse(engine.pageContext.hasNextWrittenPage)
    }

    // MARK: - Turning

    func testTurningForwardLandsOnTheNextPagesTopEdge() {
        look(atPage: 0)
        engine.goToNextPage()

        let jump = engine.consumeJump()
        XCTAssertEqual(jump?.globalY, NotebookGeometry.segmentTop(index: 1))
    }

    func testTurningForwardFromTheLastPageGrowsTheNotebook() async {
        let last = engine.segments.count - 1
        look(atPage: last)
        engine.goToNextPage()

        // The notebook has to grow first, so the jump arrives a beat later.
        try? await Task.sleep(for: .milliseconds(200))

        XCTAssertGreaterThan(engine.segments.count, last + 1)
        XCTAssertEqual(
            engine.consumeJump()?.globalY,
            NotebookGeometry.segmentTop(index: last + 1)
        )
    }

    func testTurningBackFromTheFirstPageGoesNowhere() {
        look(atPage: 0)
        engine.goToPreviousPage()
        XCTAssertEqual(engine.consumeJump()?.globalY, 0)
    }

    // MARK: - Ink written across the old seam

    func testInkStoredBelowAPagesEdgeIsCarriedOntoTheNextPage() async {
        // Exactly what the old continuous-paper notebook produced: a stroke
        // dragged past the bottom of a page, stored in that page at a Y beyond
        // the page's own height. The canvas clips now, so it would vanish —
        // unless it is moved to the page it visually sits on.
        let first = engine.segmentOrder[0]
        let second = engine.segmentOrder[1]

        let overflowY = NotebookGeometry.segmentHeight + 120
        let points = (0..<12).map { step in
            PKStrokePoint(
                location: CGPoint(x: 200 + Double(step) * 9, y: overflowY),
                timeOffset: Double(step) * 0.01,
                size: CGSize(width: 3.6, height: 3.6),
                opacity: 1,
                force: 0.7,
                azimuth: 1,
                altitude: 1
            )
        }
        let overflow = PKStroke(
            ink: PKInk(.pen, color: .black),
            path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 0))
        )
        let onPage = PersistenceTests.makeDrawing(strokeCount: 2).strokes

        engine.writingEnded(inSegment: first, drawing: PKDrawing(strokes: onPage + [overflow]))
        await engine.flush()

        // Reopen so the page is read back off disk, which is where the repair
        // runs. The second page must be loaded for the ink to have somewhere
        // to land.
        await engine.open()
        await engine.loadInk(for: second)
        await engine.loadInk(for: first)

        XCTAssertEqual(engine.segment(withID: first)?.drawing.strokes.count, 2)
        XCTAssertEqual(engine.segment(withID: second)?.drawing.strokes.count, 1)

        // And it landed at the top of the page below, one page's height up
        // from where it was stored.
        let moved = engine.segment(withID: second)?.drawing.strokes.first
        XCTAssertEqual(moved?.renderBounds.midY ?? .nan, 120, accuracy: 30)
    }

    func testInkWithinThePageIsLeftAlone() async {
        let first = engine.segmentOrder[0]
        engine.writingEnded(
            inSegment: first,
            drawing: PersistenceTests.makeDrawing(strokeCount: 4)
        )
        await engine.flush()

        await engine.open()
        await engine.loadInk(for: engine.segmentOrder[1])
        await engine.loadInk(for: first)

        XCTAssertEqual(engine.segment(withID: first)?.drawing.strokes.count, 4)
        XCTAssertTrue(engine.segment(withID: engine.segmentOrder[1])?.drawing.strokes.isEmpty ?? false)
    }
}
