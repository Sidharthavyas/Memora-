//
//  PaperSurfaceTests.swift
//  MemoraTests
//
//  The writing surface, measured rather than eyeballed.
//
//  Both of the bugs this file guards against were invisible in code review
//  and unmistakable in a screenshot:
//
//    1. `UIGraphicsImageRendererContext.fill(_:)` composites with the *copy*
//       blend mode, so a rule painted at 3.5% alpha landed as pure black.
//       The page looked like hard-ruled school stationery at every zoom.
//    2. The renderer rounds its pixel canvas up from size × scale, so at any
//       fractional zoom the last pixel column and row fell outside the fill
//       and — in an opaque format — stayed black. Tiling that printed a black
//       grid across the paper.
//
//  Neither is the kind of thing to re-discover by looking.
//

import XCTest
import UIKit
@testable import Memora

final class PaperSurfaceTests: XCTestCase {

    private let paper = UIColor(red: 0.988, green: 0.988, blue: 0.984, alpha: 1)
    private let rule = UIColor(white: 0.114, alpha: 0.035)

    /// Reads one pixel out of a rendered tile.
    private func pixel(_ image: UIImage, x: Int, y: Int) throws -> (r: Int, g: Int, b: Int) {
        let cg = try XCTUnwrap(image.cgImage)
        let width = cg.width
        let height = cg.height
        XCTAssertTrue(x < width && y < height, "pixel out of range")

        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(
            CGContext(
                data: &bytes,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        let offset = (y * width + x) * 4
        return (Int(bytes[offset]), Int(bytes[offset + 1]), Int(bytes[offset + 2]))
    }

    /// Every scale the app can actually ask for: 1× and 2× screens, and the
    /// fractional scales that fit-to-width and pinch-zoom produce.
    private let scales: [CGFloat] = [1, 2, 2.38, 2.5, 3, 3.47, 4]

    func testTheRuleIsAFaintGuideAndNotABlackLine() throws {
        for scale in scales {
            let tile = PaperView.ruleTile(paper: paper, rule: rule, scale: scale)
            let cg = try XCTUnwrap(tile.cgImage)

            // The rule sits at the tile's phase offset; find the darkest row.
            var darkest = (row: 0, value: 255 * 3)
            for row in 0..<cg.height {
                let sample = try pixel(tile, x: cg.width / 2, y: row)
                let total = sample.r + sample.g + sample.b
                if total < darkest.value { darkest = (row, total) }
            }

            let line = try pixel(tile, x: cg.width / 2, y: darkest.row)
            // 3.5% of near-black over near-white paper is around 244.
            XCTAssertGreaterThan(
                line.r, 225,
                "at scale \(scale) the rule rendered at \(line) — far darker than 3.5% ink"
            )
            XCTAssertLessThan(
                line.r, 251,
                "at scale \(scale) the rule is invisible: \(line) against paper"
            )
        }
    }

    func testNoPixelOfTheTileIsLeftUnpainted() throws {
        // The bug this catches produced a black grid, so the test is simply:
        // nothing in the tile is black, at any scale, anywhere.
        for scale in scales {
            let tile = PaperView.ruleTile(paper: paper, rule: rule, scale: scale)
            let cg = try XCTUnwrap(tile.cgImage)

            for y in 0..<cg.height {
                for x in 0..<cg.width {
                    let sample = try pixel(tile, x: x, y: y)
                    XCTAssertGreaterThan(
                        sample.r, 200,
                        "scale \(scale): pixel (\(x),\(y)) is \(sample) — the fill did not reach it"
                    )
                }
            }
        }
    }

    func testThePaperItselfIsTheTokenColour() throws {
        let tile = PaperView.ruleTile(paper: paper, rule: rule, scale: 2)
        // Row 0 is above the first rule, so it is pure paper.
        let sample = try pixel(tile, x: 0, y: 0)
        XCTAssertEqual(sample.r, 252)
        XCTAssertEqual(sample.g, 252)
        XCTAssertEqual(sample.b, 251)
    }

    // MARK: - Geometry

    func testSegmentHeightIsAnExactMultipleOfTheRule() {
        // Any remainder here puts a seam mid-rule, and the notebook stops
        // looking continuous at every segment boundary.
        let remainder = NotebookGeometry.segmentHeight.truncatingRemainder(
            dividingBy: NotebookGeometry.ruleHeight
        )
        XCTAssertEqual(remainder, 0, accuracy: 0.0001)
        XCTAssertEqual(
            NotebookGeometry.segmentHeight,
            NotebookGeometry.ruleHeight * CGFloat(NotebookGeometry.rulesPerSegment)
        )
    }

    func testTheRulePhaseIsInsideOneRule() {
        let phase = (NotebookGeometry.ruleOffset + NotebookGeometry.ruleHeight - 1)
            .truncatingRemainder(dividingBy: NotebookGeometry.ruleHeight)
        XCTAssertGreaterThanOrEqual(phase, 0)
        XCTAssertLessThan(phase, NotebookGeometry.ruleHeight)
    }

    func testTheSheetInsetCostsNoWritingWidth() {
        // The page's logical width is what decides how much fits on a line.
        // Insetting the sheet may only change the scale it is drawn at.
        XCTAssertEqual(NotebookGeometry.paperWidth, 1000)
        XCTAssertLessThan(NotebookGeometry.sheetInset, 16)
        XCTAssertLessThanOrEqual(NotebookGeometry.sheetInsetPhone, NotebookGeometry.sheetInset)
    }

    func testTheViewportPlacesOverlaysAgainstTheSheetNotTheWindow() {
        let viewport = NotebookViewport(
            scale: 2,
            offsetUnits: 100,
            heightUnits: 400,
            contentHeightUnits: 4000,
            sheetOrigin: CGPoint(x: 10, y: 42),
            sheetWidth: 1000
        )
        // A glyph anchored at the top of the visible page belongs at the top
        // of the *sheet*, 42 points down, not at the window's corner.
        XCTAssertEqual(viewport.pointY(forGlobalY: 100), 42)
        XCTAssertEqual(viewport.pointY(forGlobalY: 150), 42 + 100)
    }
}
