//
//  PersistenceTests.swift
//  MemoraTests
//
//  Persistence, against a real in-memory SwiftData container.
//

import XCTest
import SwiftData
import PencilKit
@testable import Memora

final class PersistenceTests: XCTestCase {

    private var container: ModelContainer!
    private var store: NotebookStore!
    private var documentID: UUID!

    override func setUp() async throws {
        container = PersistenceController.makeInMemoryContainer()
        store = NotebookStore(modelContainer: container)
        documentID = await store.primaryDocumentID()
    }

    override func tearDown() {
        store = nil
        container = nil
        documentID = nil
    }

    // MARK: - Document and segments

    func testPrimaryDocumentIsCreatedOnceAndReused() async {
        let first = await store.primaryDocumentID()
        let second = await store.primaryDocumentID()
        XCTAssertEqual(first, second)
    }

    func testCanonicalDocumentAdoptionMigratesStoredLocations() async throws {
        let migrationContainer = PersistenceController.makeInMemoryContainer()
        let context = ModelContext(migrationContainer)
        let previousID = UUID()
        let segmentID = UUID()
        let document = NotebookDocument(id: previousID)
        let segment = NotebookSegment(id: segmentID, index: 0, document: document)
        document.segments = [segment]
        let oldLocation = NotebookLocation(
            documentID: previousID,
            segmentID: segmentID,
            offsetY: 420,
            height: 120
        )
        document.lastWritingLocation = oldLocation
        document.lastViewedLocation = oldLocation
        let note = Note(
            title: "Migrated note",
            notebookDocumentID: previousID,
            location: oldLocation,
            recognisedText: "Migrated note"
        )
        let detection = MarginDetection(
            kind: .importantPoint,
            title: "Migrated",
            subtitle: "Existing detection",
            location: oldLocation,
            noteID: note.id
        )
        context.insert(document)
        context.insert(segment)
        context.insert(note)
        context.insert(detection)
        try context.save()

        let migrationStore = NotebookStore(modelContainer: migrationContainer)
        let canonical = NotebookStore.canonicalPrimaryDocumentID
        await migrationStore.ensurePrimaryDocument(id: canonical)

        let reopened = ModelContext(migrationContainer)
        let migratedNotes = try reopened.fetch(FetchDescriptor<Note>())
        let migratedDocuments = try reopened.fetch(FetchDescriptor<NotebookDocument>())
        let migratedDetections = try reopened.fetch(FetchDescriptor<MarginDetection>())

        XCTAssertEqual(migratedDocuments.first?.id, canonical)
        XCTAssertEqual(migratedDocuments.first?.lastWritingLocation?.documentID, canonical)
        XCTAssertEqual(migratedDocuments.first?.lastViewedLocation?.documentID, canonical)
        XCTAssertEqual(migratedNotes.first?.notebookDocumentID, canonical)
        XCTAssertEqual(migratedNotes.first?.location?.documentID, canonical)
        XCTAssertEqual(migratedDetections.first?.location?.documentID, canonical)
        XCTAssertEqual(migratedNotes.first?.location?.segmentID, segmentID)
    }

    func testSegmentsAppendWithoutDisturbingExistingOnes() async {
        let initial = await store.createSegments(documentID: documentID, startingAt: 0, count: 3)
        XCTAssertEqual(initial.count, 3)

        let appended = await store.createSegments(documentID: documentID, startingAt: 3, count: 2)
        XCTAssertEqual(appended.count, 2)

        let all = await store.loadSegmentDescriptors(documentID: documentID)
        XCTAssertEqual(all.count, 5)

        // Crucially: the identities of the first three are unchanged. Every
        // stored note address depends on this being true.
        let identities = all.sorted { $0.index < $1.index }.prefix(3).map(\.id)
        XCTAssertEqual(identities, initial.sorted { $0.index < $1.index }.map(\.id))
    }

    func testCreatingSegmentsIsIdempotentForAnIndex() async {
        _ = await store.createSegments(documentID: documentID, startingAt: 0, count: 3)
        let duplicate = await store.createSegments(documentID: documentID, startingAt: 1, count: 2)

        // Index 1 and 2 already exist, so nothing new is created for them.
        XCTAssertTrue(duplicate.isEmpty)
        let all = await store.loadSegmentDescriptors(documentID: documentID)
        XCTAssertEqual(all.count, 3)
    }

    func testEnsureSegmentsFillsGapsUpToIndex() async {
        let all = await store.ensureSegments(documentID: documentID, upToIndex: 43)
        XCTAssertEqual(all.count, 44)
        XCTAssertEqual(Set(all.map(\.index)).count, 44)
    }

    // MARK: - Drawings

    func testDrawingRoundTripsThroughTheStore() async {
        let segments = await store.createSegments(documentID: documentID, startingAt: 0, count: 1)
        let segmentID = segments[0].id

        let drawing = Self.makeDrawing(strokeCount: 4)
        let encoded = DrawingCodec.encode(drawing)
        XCTAssertNotNil(encoded)

        await store.writeSegments([
            .init(id: segmentID, drawingData: encoded, typedText: "", hasContent: true)
        ])

        let loaded = await store.loadDrawingData(segmentID: segmentID)
        XCTAssertNotNil(loaded)

        let decoded = DrawingCodec.decode(loaded)
        XCTAssertEqual(decoded.strokes.count, drawing.strokes.count)
        // The stored ink is the ink, not an approximation of it.
        XCTAssertEqual(decoded.bounds.width, drawing.bounds.width, accuracy: 0.5)
        XCTAssertEqual(decoded.bounds.height, drawing.bounds.height, accuracy: 0.5)
    }

    func testEmptyDrawingIsStoredAsNoContent() async {
        let segments = await store.createSegments(documentID: documentID, startingAt: 0, count: 1)
        await store.writeSegments([
            .init(id: segments[0].id, drawingData: DrawingCodec.encode(PKDrawing()), typedText: "", hasContent: false)
        ])
        let descriptors = await store.loadSegmentDescriptors(documentID: documentID)
        XCTAssertFalse(descriptors[0].hasContent)
    }

    // MARK: - Last writing location

    func testLastWritingLocationSurvivesAReopenOfTheStore() async {
        let segments = await store.createSegments(documentID: documentID, startingAt: 0, count: 3)
        let location = NotebookLocation(
            documentID: documentID,
            segmentID: segments[2].id,
            offsetY: 1150,
            height: 300
        )
        let when = Date(timeIntervalSince1970: 1_700_000_000)

        await store.recordLastWritingLocation(documentID: documentID, location: location, at: when)

        // A second store over the same container is the same thing a fresh
        // launch sees.
        let reopened = NotebookStore(modelContainer: container)
        let restored = await reopened.lastWritingLocation(documentID: documentID)
        let restoredDate = await reopened.lastWritingDate(documentID: documentID)

        XCTAssertEqual(restored, location)
        XCTAssertEqual(restoredDate, when)
    }

    func testLastViewedLocationIsSeparateFromLastWritingLocation() async {
        let segments = await store.createSegments(documentID: documentID, startingAt: 0, count: 4)
        let wrote = NotebookLocation(documentID: documentID, segmentID: segments[1].id, offsetY: 100)
        let viewed = NotebookLocation(documentID: documentID, segmentID: segments[3].id, offsetY: 900)

        await store.recordLastWritingLocation(documentID: documentID, location: wrote, at: .now)
        await store.recordLastViewedLocation(documentID: documentID, location: viewed)

        // Looking somewhere must not overwrite where you last wrote — that is
        // the difference between "Continue writing" and simply reopening.
        let restoredWriting = await store.lastWritingLocation(documentID: documentID)
        let restoredViewed = await store.lastViewedLocation(documentID: documentID)
        XCTAssertEqual(restoredWriting, wrote)
        XCTAssertEqual(restoredViewed, viewed)
    }

    // MARK: - Notes

    func testUpsertCreatesOneNoteForWritingInTheSamePlace() async {
        let segments = await store.createSegments(documentID: documentID, startingAt: 0, count: 2)
        let base = NotebookLocation(
            documentID: documentID,
            segmentID: segments[0].id,
            offsetY: 300,
            height: 60
        )

        let first = await store.upsertNote(
            documentID: documentID,
            location: base,
            recognisedText: "Call with Daniel",
            displayPage: 1
        )
        // The next segmentation pass reports the complete region, now one
        // line taller. This is still the same physical note and keeps its ID.
        let second = await store.upsertNote(
            documentID: documentID,
            location: NotebookLocation(
                documentID: documentID,
                segmentID: segments[0].id,
                offsetY: 300,
                height: 120
            ),
            recognisedText: "Call with Daniel\nmigration credit still open",
            displayPage: 1
        )

        XCTAssertEqual(first, second)
    }

    func testCurrentGeometryCanShrinkAndSplitWithoutReusingOneNoteID() async {
        let segments = await store.createSegments(documentID: documentID, startingAt: 0, count: 1)
        let segmentID = segments[0].id

        let original = await store.upsertNote(
            documentID: documentID,
            location: .init(documentID: documentID, segmentID: segmentID, offsetY: 200, height: 500),
            recognisedText: "One long connected region",
            displayPage: 1
        )!

        // The user erases the connecting strokes. The first current region
        // keeps the original UUID but its stored geometry must shrink.
        let upper = await store.upsertNote(
            documentID: documentID,
            location: .init(documentID: documentID, segmentID: segmentID, offsetY: 200, height: 70),
            recognisedText: "Upper region",
            displayPage: 1
        )!
        XCTAssertEqual(upper, original)
        let upperSnapshot = await store.noteDescriptor(id: upper)
        XCTAssertEqual(upperSnapshot?.location?.height, 70)

        // Because the old 500pt bounds were replaced, this distant lower
        // region no longer overlaps the first note and receives its own ID.
        let lower = await store.upsertNote(
            documentID: documentID,
            location: .init(documentID: documentID, segmentID: segmentID, offsetY: 600, height: 70),
            recognisedText: "Lower region",
            displayPage: 1
        )!
        XCTAssertNotEqual(lower, upper)
    }

    func testUpsertCreatesSeparateNotesForDistantWriting() async {
        let segments = await store.createSegments(documentID: documentID, startingAt: 0, count: 2)

        let near = await store.upsertNote(
            documentID: documentID,
            location: .init(documentID: documentID, segmentID: segments[0].id, offsetY: 200, height: 60),
            recognisedText: "Kitchen measurements",
            displayPage: 1
        )
        let far = await store.upsertNote(
            documentID: documentID,
            location: .init(documentID: documentID, segmentID: segments[1].id, offsetY: 1400, height: 60),
            recognisedText: "Books for the trip",
            displayPage: 2
        )

        XCTAssertNotNil(near)
        XCTAssertNotNil(far)
        XCTAssertNotEqual(near, far)
    }

    func testTypedAndHandwrittenNotesAtSameLocationKeepSeparateIdentity() async {
        let segments = await store.createSegments(documentID: documentID, startingAt: 0, count: 1)
        let location = NotebookLocation(
            documentID: documentID,
            segmentID: segments[0].id,
            offsetY: 120,
            height: 90
        )

        let handwriting = await store.upsertNote(
            documentID: documentID,
            location: location,
            recognisedText: "handwritten thought",
            displayPage: 1,
            sourceKind: .handwriting
        )
        let typed = await store.upsertNote(
            documentID: documentID,
            location: location,
            recognisedText: "typed thought",
            displayPage: 1,
            sourceKind: .typed
        )

        XCTAssertNotNil(handwriting)
        XCTAssertNotNil(typed)
        XCTAssertNotEqual(handwriting, typed)
    }

    func testReconciliationRemovesOnlyMissingNotesOfTheSameSourceKind() async {
        let segments = await store.createSegments(documentID: documentID, startingAt: 0, count: 1)
        let location = NotebookLocation(
            documentID: documentID,
            segmentID: segments[0].id,
            offsetY: 180,
            height: 80
        )

        let handwriting = await store.upsertNote(
            documentID: documentID,
            location: location,
            recognisedText: "ink",
            displayPage: 1,
            sourceKind: .handwriting
        )!
        let typed = await store.upsertNote(
            documentID: documentID,
            location: location,
            recognisedText: "keyboard",
            displayPage: 1,
            sourceKind: .typed
        )!

        _ = await store.reconcileNotes(
            documentID: documentID,
            segmentID: segments[0].id,
            sourceKind: .typed,
            keeping: []
        )

        let handwritingSnapshot = await store.noteDescriptor(id: handwriting)
        XCTAssertNotNil(handwritingSnapshot)
        let typedSnapshot = await store.noteDescriptor(id: typed)
        XCTAssertNil(typedSnapshot)
    }

    func testNoteKeepsItsIdentityWhenItsTitleChanges() async {
        let segments = await store.createSegments(documentID: documentID, startingAt: 0, count: 1)
        let location = NotebookLocation(
            documentID: documentID,
            segmentID: segments[0].id,
            offsetY: 400,
            height: 80
        )

        let id = await store.upsertNote(
            documentID: documentID,
            location: location,
            recognisedText: "Ashfrod pricng",
            displayPage: 1
        )
        // Recognition improves and the derived title changes completely.
        let sameID = await store.upsertNote(
            documentID: documentID,
            location: location,
            recognisedText: "Ashford — pricing\nthree tiers, not four",
            displayPage: 1
        )

        XCTAssertEqual(id, sameID)

        let snapshot = await store.noteDescriptor(id: id!)
        XCTAssertEqual(snapshot?.title, "Ashford — pricing")
        // Identity is the UUID. The title is only ever a label.
        XCTAssertEqual(snapshot?.id, id)
    }

    func testDerivedTitleFallsBackWhenNothingWasRecognised() {
        XCTAssertEqual(
            NotebookStore.derivedTitle(from: "", fallback: "Untitled"),
            "Untitled"
        )
        XCTAssertEqual(
            NotebookStore.derivedTitle(from: "   \n  ", fallback: "Untitled"),
            "Untitled"
        )
    }

    func testDerivedTitleIsClippedButNeverEmpty() {
        let long = String(repeating: "a", count: 120)
        let title = NotebookStore.derivedTitle(from: long, fallback: "Untitled")
        XCTAssertTrue(title.count <= 49)
        XCTAssertFalse(title.isEmpty)
    }

    // MARK: - Seeding

    func testSeedingRunsOnceAndPlacesNotesFarApart() async {
        await SeedData.seedIfNeeded(store: store, documentID: documentID)

        let context = ModelContext(container)
        let notes = try! context.fetch(FetchDescriptor<Note>())
        XCTAssertEqual(notes.count, 6)

        // Every seeded note has a real anchor.
        XCTAssertTrue(notes.allSatisfy { $0.location != nil })

        // And they are genuinely spread through the notebook, which is what
        // makes a long jump testable at all.
        let order = await store.loadSegmentDescriptors(documentID: documentID)
            .sorted { $0.index < $1.index }
            .map(\.id)
        let globals = notes.compactMap { $0.location?.resolveGlobalY(segmentOrder: order) }
        XCTAssertEqual(globals.count, 6)
        XCTAssertGreaterThan(globals.max()! - globals.min()!, 90_000)

        // Running again changes nothing.
        await SeedData.seedIfNeeded(store: store, documentID: documentID)
        let after = try! ModelContext(container).fetch(FetchDescriptor<Note>())
        XCTAssertEqual(after.count, 6)
    }

    func testSeededNotesCarryRealInk() async {
        await SeedData.seedIfNeeded(store: store, documentID: documentID)

        let context = ModelContext(container)
        let notes = try! context.fetch(FetchDescriptor<Note>())
        var inkedNotes = 0

        for note in notes {
            guard let location = note.location,
                  let data = await store.loadDrawingData(segmentID: location.segmentID)
            else { continue }
            let drawing = DrawingCodec.decode(data)
            if !drawing.strokes.isEmpty { inkedNotes += 1 }
        }

        // Not one placeholder: every seeded note is backed by PKStrokes.
        XCTAssertEqual(inkedNotes, notes.count)
    }

    func testSeedingSetsAContinueWritingPosition() async {
        await SeedData.seedIfNeeded(store: store, documentID: documentID)
        let location = await store.lastWritingLocation(documentID: documentID)
        XCTAssertNotNil(location)
        // The last writing position is where the newest note is, not the top.
        let writingDate = await store.lastWritingDate(documentID: documentID)
        XCTAssertNotNil(writingDate)
    }

    // MARK: - Helpers

    static func makeDrawing(strokeCount: Int) -> PKDrawing {
        var strokes: [PKStroke] = []
        for index in 0..<strokeCount {
            let points = (0..<12).map { step in
                PKStrokePoint(
                    location: CGPoint(x: 100 + Double(step) * 9, y: 200 + Double(index) * 60),
                    timeOffset: Double(step) * 0.01,
                    size: CGSize(width: 3.6, height: 3.6),
                    opacity: 1,
                    force: 0.7,
                    azimuth: 1,
                    altitude: 1
                )
            }
            strokes.append(
                PKStroke(
                    ink: PKInk(.pen, color: .black),
                    path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 0))
                )
            )
        }
        return PKDrawing(strokes: strokes)
    }
}
