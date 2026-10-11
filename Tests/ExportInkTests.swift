//
//  ExportInkTests.swift
//  MemoraTests
//
//  Regression: exporting while the app was in dark mode drew black ink
//  near-white on the white PDF page (seen in a real export, 11 Oct 2026).
//

import XCTest
import PencilKit
@testable import Memora

final class ExportInkTests: XCTestCase {

    /// Darkest pixel luminance (0 black … 255 white) among inked pixels.
    private func darkestInk(_ image: UIImage) -> Int {
        guard let cg = image.cgImage else { return 255 }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var darkest = 255
        for i in stride(from: 0, to: px.count, by: 4) {
            let lum = (Int(px[i]) * 299 + Int(px[i + 1]) * 587 + Int(px[i + 2]) * 114) / 1000
            darkest = min(darkest, lum)
        }
        return darkest
    }

    func testBlackInkExportsDarkEvenFromDarkMode() {
        let drawing = PersistenceTests.makeDrawing(strokeCount: 3)
        let rect = drawing.bounds.insetBy(dx: -10, dy: -10)

        var exported = UIImage()
        UITraitCollection(userInterfaceStyle: .dark).performAsCurrent {
            exported = NotebookExportService.lightImage(of: drawing, from: rect)
        }
        XCTAssertLessThan(darkestInk(exported), 80, "Ink exported from dark mode is too light to read on paper")

        // And the problem it fixes is real: a plain dark-mode render is light.
        var plain = UIImage()
        UITraitCollection(userInterfaceStyle: .dark).performAsCurrent {
            plain = drawing.image(from: rect, scale: 2)
        }
        XCTAssertGreaterThan(darkestInk(plain), darkestInk(exported))
    }
}
