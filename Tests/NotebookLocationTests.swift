//
//  NotebookLocationTests.swift
//  MemoraTests
//
//  The location model is the single most load-bearing thing in the app: if it
//  is wrong, "Go to this note" is wrong, "Continue writing" is wrong, and
//  every note card previews the wrong ink. These tests pin its guarantees.
//

import XCTest
import CoreGraphics
@testable import Memora

final class NotebookLocationTests: XCTestCase {

    private let documentID = UUID()

    /// Ten segments with stable identities.
    private func order(_ count: Int) -> [UUID] {
        (0..<count).map { _ in UUID() }
    }

    // MARK: - Basic resolution

    func testResolvesToGlobalYFromSegmentIndex() {
        let segments = order(5)
        let location = NotebookLocation(
            documentID: documentID,
            segmentID: segments[3],
            offsetY: 120
        )

        let resolved = location.resolveGlobalY(segmentOrder: segments)

        XCTAssertEqual(resolved, NotebookGeometry.segmentHeight * 3 + 120)
    }

    func testResolutionFailsClosedForUnknownSegment() {
        // A location pointing at a segment that no longer exists must resolve
        // to nil — never to zero, because zero is a *valid* place and would
        // silently scroll the user to the top of the notebook instead of
        // telling the caller something is wrong.
        let location = NotebookLocation(
            documentID: documentID,
            segmentID: UUID(),
            offsetY: 400
        )

        XCTAssertNil(location.resolveGlobalY(segmentOrder: order(4)))
    }

    // MARK: - The expansion guarantee

    func testLocationIsUnchangedWhenNotebookGrowsBelow() {
        let segments = order(3)
        let location = NotebookLocation(
            documentID: documentID,
            segmentID: segments[1],
            offsetY: 700
        )

        let before = location.resolveGlobalY(segmentOrder: segments)
        // The notebook extends: two segments appended at the end.
        let after = location.resolveGlobalY(segmentOrder: segments + order(2))

        XCTAssertEqual(before, after)
    }

    func testLocationFollowsItsInkWhenContentIsInsertedAbove() {
        // This is the reason the address is keyed on segment identity rather
        // than an index or a raw offset. If a segment is ever inserted above,
        // the note's *global* position legitimately moves — and the location
        // must move with it, pointing at the same handwriting.
        let segments = order(3)
        let location = NotebookLocation(
            documentID: documentID,
            segmentID: segments[2],
            offsetY: 300
        )

        let before = location.resolveGlobalY(segmentOrder: segments)
        let after = location.resolveGlobalY(segmentOrder: [UUID()] + segments)

        XCTAssertEqual(before, NotebookGeometry.segmentHeight * 2 + 300)
        XCTAssertEqual(after, NotebookGeometry.segmentHeight * 3 + 300)
        XCTAssertEqual(after! - before!, NotebookGeometry.segmentHeight)
    }

    // MARK: - Round trips

    func testGlobalYRoundTripsThroughLocation() {
        let segments = order(8)
        let globalY: CGFloat = NotebookGeometry.segmentHeight * 5 + 913.5

        let location = NotebookLocation.fromGlobalY(
            globalY,
            documentID: documentID,
            segmentOrder: segments
        )

        XCTAssertNotNil(location)
        XCTAssertEqual(location?.segmentID, segments[5])
        XCTAssertEqual(location!.resolveGlobalY(segmentOrder: segments)!, globalY, accuracy: 0.001)
    }

    func testRoundTripAtSegmentBoundary() {
        let segments = order(4)
        // Exactly on a seam: must land at the top of the *next* segment, not
        // at the bottom of the previous one, so a note written on the first
        // line of a segment is anchored there.
        let globalY = NotebookGeometry.segmentHeight * 2

        let location = NotebookLocation.fromGlobalY(
            globalY,
            documentID: documentID,
            segmentOrder: segments
        )

        XCTAssertEqual(location?.segmentID, segments[2])
        XCTAssertEqual(location?.offsetY, 0)
    }

    func testRangeResolutionCoversWholeNote() {
        let segments = order(6)
        let location = NotebookLocation(
            documentID: documentID,
            segmentID: segments[4],
            offsetY: 200,
            height: 460
        )

        let range = location.resolveGlobalRange(segmentOrder: segments)

        XCTAssertNotNil(range)
        XCTAssertEqual(range!.lowerBound, NotebookGeometry.segmentHeight * 4 + 200)
        XCTAssertEqual(range!.upperBound, NotebookGeometry.segmentHeight * 4 + 660)
    }

    // MARK: - Persistence

    func testLocationSurvivesCodableRoundTrip() {
        // "Survives app restart" reduces to this: the address is encoded into
        // the store and decoded back identically.
        let original = NotebookLocation(
            documentID: documentID,
            segmentID: UUID(),
            offsetY: 1234.5,
            offsetX: 130,
            height: 415.25
        )

        let data = try! JSONEncoder().encode(original)
        let decoded = try! JSONDecoder().decode(NotebookLocation.self, from: data)

        XCTAssertEqual(original, decoded)
    }

    func testNegativeOffsetsAreClamped() {
        let location = NotebookLocation(
            documentID: documentID,
            segmentID: UUID(),
            offsetY: -50,
            height: -10
        )

        XCTAssertEqual(location.offsetY, 0)
        XCTAssertEqual(location.height, 0)
    }
}

// MARK: - Geometry

final class NotebookGeometryTests: XCTestCase {

    func testSegmentHeightIsAnExactMultipleOfTheRuleHeight() {
        // If this ever stops being exact, ruled lines will visibly break at
        // every segment seam.
        let rules = NotebookGeometry.segmentHeight / NotebookGeometry.ruleHeight
        XCTAssertEqual(rules, CGFloat(NotebookGeometry.rulesPerSegment))
        XCTAssertEqual(rules.truncatingRemainder(dividingBy: 1), 0)
    }

    func testSplitAndSegmentTopAreInverses() {
        for index in 0..<50 {
            let top = NotebookGeometry.segmentTop(index: index)
            let split = NotebookGeometry.split(globalY: top + 42)
            XCTAssertEqual(split.index, index)
            XCTAssertEqual(split.y, 42, accuracy: 0.0001)
        }
    }

    func testContentHeightGrowsLinearly() {
        XCTAssertEqual(
            NotebookGeometry.contentHeight(segmentCount: 10),
            NotebookGeometry.segmentHeight * 10
        )
    }

    func testNoFixedPaperRatioExists() {
        // There is no aspect ratio, no page count and no maximum. The only
        // thing that determines the notebook's height is how many segments
        // exist, and that number only ever goes up.
        let small = NotebookGeometry.contentHeight(segmentCount: 3)
        let large = NotebookGeometry.contentHeight(segmentCount: 4000)
        XCTAssertGreaterThan(large, small)
        XCTAssertEqual(large / small, 4000.0 / 3.0, accuracy: 0.0001)
    }
}
