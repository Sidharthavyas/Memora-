//
//  HandwritingRecognitionTests.swift
//  MemoraTests
//
//  Recognition quality, measured instead of eyeballed.
//
//  "The OCR is bad" is not something you can act on. This harness writes known
//  phrases as real PKStrokes, runs the actual recogniser over them, and scores
//  what comes back — so a change to the pipeline can be shown to help rather
//  than argued about. Printing the table is the point; the assertions are a
//  floor, kept loose enough that a synthesiser tweak does not fail the suite.
//
//  Synthesised strokes are not a human hand. They are, however, the only
//  reproducible handwriting available to a test, and they exercise every stage
//  that a real page does: render, flatten, Vision, candidate selection.
//

import XCTest
import PencilKit
import SwiftData
import UIKit
@testable import Memora

final class HandwritingRecognitionTests: XCTestCase {

    /// One phrase, written at a given size, with the ink colour a reader might
    /// actually have selected.
    private struct Sample {
        let text: String
        let scale: CGFloat
        let ink: UIColor
        var label: String { "\(text) @\(scale)×" }
    }

    private static let ink = UIColor(red: 0.114, green: 0.114, blue: 0.122, alpha: 1)
    /// What ink index 0 resolves to in dark appearance — near-white.
    private static let darkModeInk = UIColor(red: 0.95, green: 0.95, blue: 0.96, alpha: 1)

    private func samples() -> [Sample] {
        [
            // The reader's own failing case: two names, nothing else.
            Sample(text: "Sid", scale: 1.6, ink: Self.ink),
            Sample(text: "Nidhi", scale: 1.6, ink: Self.ink),
            Sample(text: "Sid and Nidhi", scale: 1.2, ink: Self.ink),
            Sample(text: "call Nidhi tomorrow", scale: 1, ink: Self.ink),
            Sample(text: "milk and eggs", scale: 1, ink: Self.ink),
            Sample(text: "meeting at 5pm", scale: 1, ink: Self.ink),
            Sample(text: "the notebook never ends", scale: 0.8, ink: Self.ink),
            // Ink a reader can actually choose, which must not change the result.
            Sample(text: "Sid and Nidhi", scale: 1.2, ink: .systemBlue),
            Sample(text: "Sid and Nidhi", scale: 1.2, ink: Self.darkModeInk)
        ]
    }

    /// Writes one phrase and returns the drawing plus the region a real
    /// segmentation pass would hand to the recogniser.
    private func write(_ sample: Sample) -> (PKDrawing, CGRect) {
        var synth = HandwritingSynthesizer(seed: 0x5EED_1234)
        let (strokes, _) = synth.write(
            sample.text,
            origin: CGPoint(x: NotebookGeometry.writingMarginLeading, y: 200),
            width: NotebookGeometry.paperWidth
                - NotebookGeometry.writingMarginLeading
                - NotebookGeometry.writingMarginTrailing,
            scale: sample.scale,
            ink: sample.ink
        )
        let drawing = PKDrawing(strokes: strokes)
        let regions = NoteSegmentationService().regions(in: drawing)
        // Fall back to the drawing's own bounds if segmentation declined it,
        // so a segmentation change cannot silently empty this test.
        let rect = regions.first?.bounds ?? drawing.bounds
        return (drawing, rect)
    }

    /// 0…1, where 1 is an exact match. Case- and whitespace-insensitive,
    /// because neither is what the reader is complaining about.
    private func similarity(_ produced: String, _ expected: String) -> Double {
        let a = Array(produced.lowercased().filter { !$0.isWhitespace })
        let b = Array(expected.lowercased().filter { !$0.isWhitespace })
        if a.isEmpty && b.isEmpty { return 1 }
        guard !a.isEmpty, !b.isEmpty else { return 0 }

        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                current[j] = min(
                    previous[j] + 1,
                    current[j - 1] + 1,
                    previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)
                )
            }
            swap(&previous, &current)
        }
        let distance = Double(previous[b.count])
        return max(0, 1 - distance / Double(max(a.count, b.count)))
    }

    func testRecognitionQualityAcrossRealisticSamples() async throws {
        let recognizer = HandwritingRecognizer()
        var scores: [Double] = []
        var report = "\n  recognition quality\n  " + String(repeating: "-", count: 74) + "\n"

        for sample in samples() {
            let (drawing, rect) = write(sample)
            let produced: String
            do {
                produced = try await recognizer.recognise(drawing: drawing, rect: rect)
            } catch {
                produced = "<\(error)>"
            }
            let score = similarity(produced, sample.text)
            scores.append(score)
            report += String(
                format: "  %-26@ -> %-30@ %.2f\n",
                sample.label as NSString,
                produced.replacingOccurrences(of: "\n", with: " ⏎ ") as NSString,
                score
            )
        }

        let mean = scores.reduce(0, +) / Double(scores.count)
        report += String(format: "  %-26s    mean %.2f\n", "", mean)
        print(report)

        // Measured floor. The pipeline scored 0.70 before tuning and 0.78
        // after; 0.72 leaves room for Vision's own variation between OS
        // releases while still catching a real regression.
        XCTAssertGreaterThan(mean, 0.72, "mean recognition similarity regressed\(report)")
    }

    /// The reader's ink colour is a preference, not a recognition setting.
    /// White ink on the dark page used to flatten to white-on-white and
    /// recognise as nothing at all.
    func testInkColourDoesNotChangeWhatIsRead() async throws {
        let recognizer = HandwritingRecognizer()
        let phrase = "Sid and Nidhi"

        // Yellow is the worst case there is: against white paper it is nearly
        // invisible, and flattening ink *colour* onto white used to lose it
        // completely.
        let yellow = UIColor(red: 1, green: 0.84, blue: 0.04, alpha: 1)

        var results: [String] = []
        for ink in [Self.ink, UIColor.systemBlue, Self.darkModeInk, yellow] {
            let (drawing, rect) = write(Sample(text: phrase, scale: 1.2, ink: ink))
            results.append(try await recognizer.recognise(drawing: drawing, rect: rect))
        }

        for (index, result) in results.enumerated() {
            XCTAssertFalse(
                result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                "ink \(index) recognised as nothing at all"
            )
        }
        // Same strokes, same reading, whatever colour they were laid down in.
        XCTAssertEqual(results[0], results[1], "blue ink read differently from dark ink")
        XCTAssertEqual(results[0], results[2], "light ink read differently from dark ink")
        XCTAssertEqual(results[0], results[3], "yellow ink read differently from dark ink")
    }
}

// MARK: - Saying so when the writing could not be read

@MainActor
final class UnrecognisedWritingTests: XCTestCase {

    private var container: ModelContainer!
    private var store: NotebookStore!
    private var documentID: UUID!
    private var segmentID: UUID!

    override func setUp() async throws {
        container = PersistenceController.makeInMemoryContainer()
        store = NotebookStore(modelContainer: container)
        documentID = await store.primaryDocumentID()
        segmentID = await store.createSegments(documentID: documentID, startingAt: 0, count: 1)[0].id
    }

    override func tearDown() {
        store = nil
        container = nil
        documentID = nil
        segmentID = nil
    }

    private func location() -> NotebookLocation {
        NotebookLocation(documentID: documentID, segmentID: segmentID, offsetY: 300, height: 70)
    }

    func testUnreadableWritingGetsAMarginGlyphInsteadOfSilence() async {
        let noteID = await store.upsertNote(
            documentID: documentID,
            location: location(),
            recognisedText: "",
            displayPage: 1
        )!

        await store.markRegionUnrecognised(noteID: noteID, location: location())

        let detections = await store.loadUnresolvedDetections(documentID: documentID)
        XCTAssertEqual(detections.map(\.kind), [.unrecognised])
        // It carries no reading, because there isn't one. The sheet's copy
        // says so rather than inventing a title.
        XCTAssertNil(detections.first?.relatedTaskID)
        XCTAssertNil(detections.first?.relatedEventID)
    }

    func testTheSameRegionIsOnlyEverMarkedOnce() async {
        let noteID = await store.upsertNote(
            documentID: documentID,
            location: location(),
            recognisedText: "",
            displayPage: 1
        )!

        for _ in 0..<4 {
            await store.markRegionUnrecognised(noteID: noteID, location: location())
        }

        let detections = await store.loadUnresolvedDetections(documentID: documentID)
        XCTAssertEqual(detections.count, 1)
    }

    func testReadingItLaterWithdrawsTheAdmission() async {
        let noteID = await store.upsertNote(
            documentID: documentID,
            location: location(),
            recognisedText: "",
            displayPage: 1
        )!
        await store.markRegionUnrecognised(noteID: noteID, location: location())

        // The reader goes over the words again and this time it reads.
        _ = await store.upsertNote(
            documentID: documentID,
            location: location(),
            recognisedText: "call Nidhi tomorrow",
            displayPage: 1
        )
        await store.clearUnrecognisedMark(noteID: noteID)

        let detections = await store.loadUnresolvedDetections(documentID: documentID)
        XCTAssertTrue(detections.isEmpty)
    }

    func testClearingLeavesRealDetectionsAlone() async {
        let text = "Call Priya tomorrow"
        let noteID = await store.upsertNote(
            documentID: documentID,
            location: location(),
            recognisedText: text,
            displayPage: 1
        )!
        await store.applyLocalExtraction(NoteItemExtractor.extract(from: text), to: noteID)
        await store.markRegionUnrecognised(noteID: noteID, location: location())

        await store.clearUnrecognisedMark(noteID: noteID)

        let detections = await store.loadUnresolvedDetections(documentID: documentID)
        XCTAssertEqual(detections.count, 1)
        XCTAssertNotEqual(detections.first?.kind, .unrecognised)
    }
}
