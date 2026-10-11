//
//  RealHandwritingTests.swift
//  MemoraTests
//
//  Recognition accuracy on REAL Apple Pencil handwriting — five pages written
//  in Memora on an iPad (11 Oct 2026) and exported, kept as fixtures in
//  Tests/Fixtures/RealHandwriting as transparent ink-only PNGs (the shape the
//  app's own render hands the recogniser).
//
//  Ground truth is exactly what was written, including the writer's own
//  spellings ("swipped", "comared"); scoring is case- and spacing-insensitive.
//
//  Baseline (iOS simulator, real Vision): see `maximumMeanWER` below. Before
//  language correction was enabled, the same pages measured mean WER ≈ 0.44
//  (macOS Vision, same settings otherwise).
//

import XCTest
@testable import Memora

final class RealHandwritingTests: XCTestCase {

    static let pages: [(file: String, truth: String)] = [
        ("page1", "1) Read about the latest AI News today at 12 PM 2) Limited option of Pen Selection 3) Give more Creativity, all its just a note taking APP."),
        ("page3", "1) Use of science tools as of now improved the ability to put on with the"),
        ("page5", "NOTES of Meet 1) The operational efficiency dropped by 15%. 2) Need to work on inventory management 3) The work of Production need upliftment 4) All crocheters are too be reappointment"),
        ("page7", "1) For long years the ERA of Questioning was not perfected"),
        ("page9", "Memora Improvements 1) Add as task should get swipped left and removed it feels annoying as it comes in the left by we start for there 2) Each handwriting, i am writing with Apple Pencil, the recognition is not perfect 3) Improve the, like I have seen Pages in iPhone the reconsnize, although they arent that perfect 4) The work need to be done abit in summarizing, like most of time it doesn't work, 5) I am testing live on ipad only. 6) The Settings Page feels a bit laggy comared to usual pages. 7)")
    ]

    /// Measured 2026-10-11 on the iOS simulator: correction on with fallback,
    /// mean CER 0.061, WER 0.280 (correction off: WER ≈ 0.37–0.44). Floors set
    /// just above. Lower only with a measured reason.
    static let maximumMeanWER = 0.32
    static let maximumMeanCER = 0.075

    private func image(named name: String) throws -> CGImage {
        let bundle = Bundle(for: Self.self)
        let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "png"),
                                "Fixture \(name).png is not in the test bundle")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    func testRealHandwritingAccuracy() async throws {
        var lines = ["REAL Apple Pencil handwriting, 5 pages", "", "page  | CER   | WER   | produced"]
        var cers: [Double] = [], wers: [Double] = []
        for page in Self.pages {
            let produced = try await HandwritingRecognizer().recognise(image: try image(named: page.file))
                .replacingOccurrences(of: "\n", with: " ")
            let cer = HandwritingCorpusTests.cer(produced, page.truth)
            let wer = HandwritingCorpusTests.wer(produced, page.truth)
            cers.append(cer); wers.append(wer)
            lines.append(String(format: "%@ | %.3f | %.3f | %@", page.file as NSString, cer, wer, String(produced.prefix(160)) as NSString))
        }
        let meanCER = cers.reduce(0, +) / Double(cers.count)
        let meanWER = wers.reduce(0, +) / Double(wers.count)
        lines.append(String(format: "\nMean CER %.3f · mean WER %.3f", meanCER, meanWER))
        let report = lines.joined(separator: "\n")
        print(report)
        let attachment = XCTAttachment(string: report)
        attachment.name = "Real handwriting report"
        attachment.lifetime = .keepAlways
        add(attachment)

        XCTAssertLessThanOrEqual(meanWER, Self.maximumMeanWER, report)
        XCTAssertLessThanOrEqual(meanCER, Self.maximumMeanCER, report)
    }

    /// The date phrase that used to read "today dt 12PM" must survive
    /// recognition well enough for the extractor to find the time.
    func testTheWrittenTimeIsUnderstood() async throws {
        let produced = try await HandwritingRecognizer().recognise(image: try image(named: "page1"))
        let firstLine = produced
            .components(separatedBy: CharacterSet(charactersIn: "\n"))
            .prefix(2).joined(separator: " ")
        let result = NoteItemExtractor.extract(from: firstLine)
        let date = result.tasks.first?.dueDate ?? result.events.first?.startDate
        XCTAssertNotNil(date, "No time understood from ‘\(firstLine)’")
        if let date { XCTAssertEqual(Calendar.current.component(.hour, from: date), 12, "‘\(firstLine)’") }
    }

    func testANameTheReaderUsesIsProtectedFromCorrection() async throws {
        // With correction on, the reader's own names must come through as
        // written. "Memora" is in the base vocabulary.
        let produced = try await HandwritingRecognizer().recognise(image: try image(named: "page9"))
        XCTAssertTrue(produced.contains("Memora"), "‘Memora’ was not read: \(produced.prefix(60))")
    }
}
