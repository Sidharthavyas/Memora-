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

        XCTAssertEqual(resolved, NotebookGeometry.pageStride * 3 + 120)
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

        XCTAssertEqual(before, NotebookGeometry.pageStride * 2 + 300)
        XCTAssertEqual(after, NotebookGeometry.pageStride * 3 + 300)
        XCTAssertEqual(after! - before!, NotebookGeometry.pageStride)
    }

    // MARK: - Round trips

    func testGlobalYRoundTripsThroughLocation() {
        let segments = order(8)
        let globalY: CGFloat = NotebookGeometry.pageStride * 5 + 913.5

        let location = NotebookLocation.fromGlobalY(
            globalY,
            documentID: documentID,
            segmentOrder: segments
        )

        XCTAssertNotNil(location)
        XCTAssertEqual(location?.segmentID, segments[5])
        XCTAssertEqual(location!.resolveGlobalY(segmentOrder: segments)!, globalY, accuracy: 0.001)
    }

    func testRoundTripAtAPageTop() {
        let segments = order(4)
        // Exactly on a page's top edge: must land at the top of *that* page,
        // not at the bottom of the one before, so a note written on the first
        // line of a page is anchored there.
        let globalY = NotebookGeometry.pageStride * 2

        let location = NotebookLocation.fromGlobalY(
            globalY,
            documentID: documentID,
            segmentOrder: segments
        )

        XCTAssertEqual(location?.segmentID, segments[2])
        XCTAssertEqual(location?.offsetY, 0)
    }

    func testAPointInTheGutterBelongsToThePageAbove() {
        let segments = order(4)
        // The gutter is bare desk between two sheets. Nothing can be written
        // there, but a scroll position can land in it — and the page it
        // belongs to is the one it just fell off, at that page's bottom edge.
        // Anything else would have the page rail name a page the reader has
        // not reached while the page they are looking at fills the screen.
        let inGutter = NotebookGeometry.segmentBottom(index: 1)
            + NotebookGeometry.pageGutter / 2

        let location = NotebookLocation.fromGlobalY(
            inGutter,
            documentID: documentID,
            segmentOrder: segments
        )

        XCTAssertEqual(location?.segmentID, segments[1])
        XCTAssertEqual(location?.offsetY, NotebookGeometry.segmentHeight)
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
        XCTAssertEqual(range!.lowerBound, NotebookGeometry.pageStride * 4 + 200)
        XCTAssertEqual(range!.upperBound, NotebookGeometry.pageStride * 4 + 660)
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
        // If this ever stops being exact, the ruling will start at a different
        // place on every page.
        let rules = NotebookGeometry.segmentHeight / NotebookGeometry.ruleHeight
        XCTAssertEqual(rules, CGFloat(NotebookGeometry.rulesPerSegment))
        XCTAssertEqual(rules.truncatingRemainder(dividingBy: 1), 0)
    }

    func testPageStrideIsAnExactMultipleOfTheRuleHeight() {
        // The gutter is two ruled lines tall precisely so this holds. Anything
        // that lays ruling out against a global Y — the PDF and PNG exports do
        // — drifts by a fraction of a line on every page if it ever stops.
        let stride = NotebookGeometry.pageStride / NotebookGeometry.ruleHeight
        XCTAssertEqual(stride.truncatingRemainder(dividingBy: 1), 0)
    }

    func testPagesAreSeparatedByRealEmptySpace() {
        // The whole point of the page model: there is a gap between the bottom
        // of one page's paper and the top of the next one's, and nothing at
        // all can be drawn in it.
        let gap = NotebookGeometry.segmentTop(index: 4)
            - NotebookGeometry.segmentBottom(index: 3)
        XCTAssertEqual(gap, NotebookGeometry.pageGutter)
        XCTAssertGreaterThan(gap, 0)
    }

    func testSplitClampsAPointInTheGutterToThePaperEdge() {
        let index = 6
        for offset in stride(from: 1, through: Int(NotebookGeometry.pageGutter), by: 8) {
            let y = NotebookGeometry.segmentBottom(index: index) + CGFloat(offset)
            let split = NotebookGeometry.split(globalY: y)
            XCTAssertEqual(split.index, index)
            XCTAssertEqual(split.y, NotebookGeometry.segmentHeight, accuracy: 0.0001)
        }
    }

    func testNearestPageTopSnapsWithinTheBook() {
        let count = 5
        // Just past a page top snaps back to it; just short of the next one
        // snaps forward.
        XCTAssertEqual(
            NotebookGeometry.nearestPageTop(
                toGlobalY: NotebookGeometry.segmentTop(index: 2) + 40,
                pageCount: count
            ),
            NotebookGeometry.segmentTop(index: 2)
        )
        XCTAssertEqual(
            NotebookGeometry.nearestPageTop(
                toGlobalY: NotebookGeometry.segmentTop(index: 3) - 40,
                pageCount: count
            ),
            NotebookGeometry.segmentTop(index: 3)
        )
        // And never past the end of the book.
        XCTAssertEqual(
            NotebookGeometry.nearestPageTop(toGlobalY: 10_000_000, pageCount: count),
            NotebookGeometry.segmentTop(index: count - 1)
        )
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
        // Ten pages and the nine gutters between them. The notebook ends at
        // the last page's bottom edge, not at a strip of empty desk below it.
        XCTAssertEqual(
            NotebookGeometry.contentHeight(segmentCount: 10),
            NotebookGeometry.pageStride * 10 - NotebookGeometry.pageGutter
        )
        XCTAssertEqual(
            NotebookGeometry.contentHeight(segmentCount: 1),
            NotebookGeometry.segmentHeight
        )
    }

    func testNoMaximumNotebookLengthExists() {
        // There is no page count and no maximum. The only thing that
        // determines the notebook's height is how many pages exist, and that
        // number only ever goes up.
        let small = NotebookGeometry.contentHeight(segmentCount: 3)
        let large = NotebookGeometry.contentHeight(segmentCount: 4000)
        XCTAssertGreaterThan(large, small)
        XCTAssertEqual(
            large - small,
            NotebookGeometry.pageStride * (4000 - 3),
            accuracy: 0.0001
        )
    }
}
