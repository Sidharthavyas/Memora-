//
//  UnloadedSegmentTests.swift
//  MemoraTests
//
//  A segment whose ink has not been read off disk yet.
//
//  The notebook keeps three live canvases and loads a segment's PKDrawing
//  lazily, so at any moment a segment can be *on screen* while its ink is
//  still on disk. Until that read lands the segment holds an empty
//  placeholder drawing, and everything that writes has to know the difference
//  between "this page is blank" and "this page has not arrived yet".
//
//  These cover the two things that went wrong when it did not: a page of
//  handwriting overwritten with nothing, and a canvas left permanently deaf
//  to the pen.
//

import XCTest
import SwiftData
import PencilKit
@testable import Memora

@MainActor
final class UnloadedSegmentTests: XCTestCase {

    private var container: ModelContainer!
    private var store: NotebookStore!
    private var engine: NotebookEngine!
    private var documentID: UUID!

    override func setUp() async throws {
        container = PersistenceController.makeInMemoryContainer()
        store = NotebookStore(modelContainer: container)
        documentID = await store.primaryDocumentID()
    }

    override func tearDown() {
        engine = nil
        store = nil
        container = nil
        documentID = nil
    }

    /// Real ink, of the kind a reader would be upset to lose.
    private func ink(seed: Int = 1) -> PKDrawing {
        let points = (0..<24).map { step in
            PKStrokePoint(
                location: CGPoint(x: 140 + Double(step) * 12, y: 300 + Double(seed) * 10),
                timeOffset: Double(step) * 0.01,
                size: CGSize(width: 3, height: 3),
                opacity: 1,
                force: 1,
                azimuth: 0,
                altitude: .pi / 2
            )
        }
        let stroke = PKStroke(
            ink: PKInk(.pen, color: .black),
            path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 0))
        )
        return PKDrawing(strokes: [stroke])
    }

    /// Opens a notebook that already has a page of handwriting on disk, and
    /// returns that segment's id. A fresh engine never has it loaded — `open`
    /// reads the segment skeleton only.
    private func openNotebookWithStoredInk() async throws -> (segmentID: UUID, stored: Data) {
        let segments = await store.createSegments(documentID: documentID, startingAt: 0, count: 3)
        let segmentID = segments[0].id
        let data = try XCTUnwrap(DrawingCodec.encode(ink()))
        _ = await store.writeSegments([
            NotebookStore.SegmentWrite(
                id: segmentID,
                drawingData: data,
                typedText: "",
                hasContent: true
            )
        ])

        engine = NotebookEngine(
            documentID: documentID,
            store: store,
            recognition: RecognitionCoordinator(),
            intelligence: AIAnalysisCoordinator(client: HTTPAIClient(), store: store),
            segmentation: NoteSegmentationService(),
            settings: AppSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        )
        await engine.open()

        let live = try XCTUnwrap(engine.segment(withID: segmentID))
        XCTAssertFalse(live.isLoaded, "the fixture requires a segment whose ink is still on disk")
        return (segmentID, data)
    }

    /// Typing on a page whose handwriting has not loaded yet must not save the
    /// empty placeholder over that handwriting.
    ///
    /// This is the sequence that lost a page: the segment comes on screen with
    /// a blank stand-in drawing, the keyboard layer is live even though the
    /// canvas is not, typing marks the segment dirty, and the autosave encodes
    /// the stand-in and writes it to disk. The ink is not recoverable — it was
    /// the only copy.
    func testTypingOnAPageWhoseInkIsStillLoadingDoesNotEraseThatInk() async throws {
        let (segmentID, stored) = try await openNotebookWithStoredInk()

        engine.typedTextChanged(inSegment: segmentID, text: "a thought", style: .default)
        await engine.flush()

        let onDisk = await store.loadDrawingData(segmentID: segmentID)
        XCTAssertEqual(onDisk, stored, "the stored handwriting was overwritten by an unloaded placeholder")
        XCTAssertEqual(DrawingCodec.decode(onDisk).strokes.count, 1)
    }

    /// And the typing itself still has to be saved. Protecting the ink must
    /// not cost the reader the words they just typed.
    func testTheTypedTextIsStillSaved() async throws {
        let (segmentID, _) = try await openNotebookWithStoredInk()

        engine.typedTextChanged(inSegment: segmentID, text: "a thought", style: .default)
        await engine.flush()

        let descriptors = await store.loadSegmentDescriptors(documentID: documentID)
        let saved = try XCTUnwrap(descriptors.first { $0.id == segmentID })
        XCTAssertEqual(saved.typedText, "a thought")
    }

    /// The page must come back to life once its ink lands.
    ///
    /// `loadInk` used to refuse to finish on any dirty segment, leaving
    /// `isLoaded` false forever — and the host gates Pencil input on exactly
    /// that flag. The result was a region of the notebook that silently would
    /// not take ink, for the rest of the session, with nothing on screen to
    /// say why.
    func testAPageTypedOnWhileLoadingStillBecomesWritableAgain() async throws {
        let (segmentID, _) = try await openNotebookWithStoredInk()

        engine.typedTextChanged(inSegment: segmentID, text: "a thought", style: .default)
        await engine.loadInk(for: segmentID)

        let live = try XCTUnwrap(engine.segment(withID: segmentID))
        XCTAssertTrue(live.isLoaded, "the segment never finished loading, so the pen stays locked out of it")
        XCTAssertEqual(live.drawing.strokes.count, 1, "the stored handwriting never reached the live segment")
    }

    /// The ordinary path is unchanged: a loaded segment saves its drawing.
    func testALoadedSegmentStillWritesItsDrawing() async throws {
        let (segmentID, _) = try await openNotebookWithStoredInk()
        await engine.loadInk(for: segmentID)

        engine.drawingChanged(inSegment: segmentID, drawing: ink(seed: 9))
        await engine.flush()

        let onDisk = await store.loadDrawingData(segmentID: segmentID)
        XCTAssertEqual(DrawingCodec.decode(onDisk).strokes.count, 1)
        let live = try XCTUnwrap(engine.segment(withID: segmentID))
        XCTAssertEqual(
            DrawingCodec.decode(onDisk).strokes.first?.renderBounds.origin.y,
            live.drawing.strokes.first?.renderBounds.origin.y,
            "the edit the reader actually made was not the one saved"
        )
    }
    /// A blank page takes ink the instant it appears.
    ///
    /// The host will not let a canvas accept a stroke until its segment
    /// reports loaded, and every segment used to report unloaded on open —
    /// blank ones included. So a fresh page sat dead under the pen until a
    /// disk read for ink that did not exist came back. Fresh pages are where
    /// new writing goes, which made this the dead spot a reader hit most.
    func testABlankPageIsWritableImmediatelyOnOpening() async throws {
        _ = await store.createSegments(documentID: documentID, startingAt: 0, count: 3)

        engine = NotebookEngine(
            documentID: documentID,
            store: store,
            recognition: RecognitionCoordinator(),
            intelligence: AIAnalysisCoordinator(client: HTTPAIClient(), store: store),
            segmentation: NoteSegmentationService(),
            settings: AppSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        )
        await engine.open()

        for id in engine.segmentOrder {
            let segment = try XCTUnwrap(engine.segment(withID: id))
            XCTAssertTrue(segment.isLoaded, "a blank page was locked against the pen while it waited for nothing")
        }
    }

    /// And a page that *does* hold ink still waits, because there is something
    /// real to wait for. Getting this backwards would show the reader a blank
    /// page and then let them write on top of ink that arrived afterwards.
    func testAPageWithStoredInkStillWaitsForIt() async throws {
        let (segmentID, _) = try await openNotebookWithStoredInk()
        let segment = try XCTUnwrap(engine.segment(withID: segmentID))
        XCTAssertFalse(segment.isLoaded)
    }

}
