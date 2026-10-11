//
//  HandwritingCorpusTests.swift
//  MemoraTests
//
//  Recognition accuracy over a fixed corpus, through the real Vision
//  recogniser, scored as character error rate (CER), word error rate (WER) and
//  — the number that matters most — how often a date, time, amount or other
//  number came back wrong.
//
//  IMPORTANT: the handwriting here is SYNTHESISED by HandwritingSynthesizer
//  (deterministic single-stroke glyphs, no colon glyph, uppercase drawn as
//  lowercase). It is reproducible and exercises the full render → Vision path,
//  but it is not a human hand. These numbers are a regression baseline for the
//  pipeline, NOT evidence of real-world accuracy. Real-hand accuracy needs real
//  samples written with an Apple Pencil on an iPad (see HANDOVER.md).
//
//  The full table is attached to the test result ("Handwriting corpus report")
//  and printed to the log.
//

import XCTest
import PencilKit
@testable import Memora

final class HandwritingCorpusTests: XCTestCase {

    // MARK: Corpus

    enum Style: String {
        case clean, small, large, slanted, tight, messy, multiline
    }

    struct Fixture {
        let id: String
        let category: String
        let text: String
        var style: Style = .clean
        var seed: UInt64 = 0x5EED_1234
    }

    /// Every expected transcription below is exactly what was written.
    static let corpus: [Fixture] = [
        // Clean printing
        Fixture(id: "clean-1", category: "clean", text: "buy milk and eggs"),
        Fixture(id: "clean-2", category: "clean", text: "call the plumber"),
        Fixture(id: "clean-3", category: "clean", text: "send the report to priya"),
        Fixture(id: "clean-4", category: "clean", text: "the notebook never ends"),
        // Names
        Fixture(id: "name-1", category: "names", text: "rahul and priya"),
        Fixture(id: "name-2", category: "names", text: "meet daniel at the office"),
        Fixture(id: "name-3", category: "names", text: "uwais patel"),
        // Dates, times, numbers, currency
        Fixture(id: "num-1", category: "numbers", text: "call rahul at 5 pm"),
        Fixture(id: "num-2", category: "numbers", text: "dentist friday 11.30 am"),
        Fixture(id: "num-3", category: "numbers", text: "submit before 15 october"),
        Fixture(id: "num-4", category: "numbers", text: "deadline 03/04/2027"),
        Fixture(id: "num-5", category: "numbers", text: "pay $250 rent"),
        Fixture(id: "num-6", category: "numbers", text: "order 12 chairs"),
        Fixture(id: "num-7", category: "numbers", text: "room 404 at 9 am"),
        // Punctuation and abbreviations
        Fixture(id: "punct-1", category: "punctuation", text: "milk, eggs, bread."),
        Fixture(id: "punct-2", category: "punctuation", text: "is it done?"),
        Fixture(id: "punct-3", category: "punctuation", text: "api review asap!"),
        // Styles: the same words, written differently
        Fixture(id: "small-1", category: "small", text: "call rahul tomorrow", style: .small),
        Fixture(id: "large-1", category: "large", text: "call rahul tomorrow", style: .large),
        Fixture(id: "slant-1", category: "slanted", text: "call rahul tomorrow", style: .slanted),
        Fixture(id: "tight-1", category: "tight", text: "call rahul tomorrow", style: .tight),
        Fixture(id: "messy-1", category: "messy", text: "call rahul tomorrow", style: .messy, seed: 7),
        Fixture(id: "messy-2", category: "messy", text: "send the report by monday", style: .messy, seed: 99),
        // Multiple lines / paragraphs
        Fixture(id: "multi-1", category: "multiline", text: "buy milk\ncall rahul at 5 pm", style: .multiline),
        Fixture(id: "multi-2", category: "multiline", text: "project notes\nfinish the api\ndeploy after review", style: .multiline),
    ]

    // MARK: Scoring

    static func normalisedChars(_ s: String) -> [Character] {
        Array(s.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " "))
    }

    static func words(_ s: String) -> [String] {
        s.lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map { String($0) }
    }

    static func levenshtein<T: Equatable>(_ a: [T], _ b: [T]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1,
                                 previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count]
    }

    static func cer(_ produced: String, _ expected: String) -> Double {
        let e = normalisedChars(expected)
        return Double(levenshtein(normalisedChars(produced), e)) / Double(max(e.count, 1))
    }

    static func wer(_ produced: String, _ expected: String) -> Double {
        let e = words(expected)
        return Double(levenshtein(words(produced), e)) / Double(max(e.count, 1))
    }

    /// Tokens whose misreading changes meaning: anything containing a digit
    /// or a currency sign.
    static func criticalTokens(_ s: String) -> [String] {
        words(s)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?")) }
            .filter { $0.contains(where: { $0.isNumber || $0 == "$" || $0 == "£" }) }
    }

    // MARK: Writing a fixture

    private func drawing(for fixture: Fixture) -> PKDrawing {
        var synth = HandwritingSynthesizer(seed: fixture.seed)
        let scale: CGFloat
        var widthMultiplier: CGFloat = 1
        switch fixture.style {
        case .small: scale = 0.7
        case .large: scale = 1.6
        case .tight: scale = 1; widthMultiplier = 0.8
        default: scale = 1
        }
        let (strokes, _) = synth.write(
            fixture.text,
            origin: CGPoint(x: NotebookGeometry.writingMarginLeading, y: 200),
            width: NotebookGeometry.paperWidth - NotebookGeometry.writingMarginLeading - NotebookGeometry.writingMarginTrailing,
            scale: scale,
            widthMultiplier: widthMultiplier
        )
        var result = strokes
        switch fixture.style {
        case .slanted:
            // About 14° of forward slant, sheared around the baseline.
            let shear = CGAffineTransform(a: 1, b: 0, c: -0.25, d: 1, tx: 0.25 * 220, ty: 0)
            result = strokes.map { var s = $0; s.transform = s.transform.concatenating(shear); return s }
        case .messy:
            // A rushed hand: each glyph nudged and rotated a little, deterministically.
            var rng = SplitMix64(seed: fixture.seed)
            result = strokes.map { stroke in
                var s = stroke
                let dx = CGFloat(rng.nextUnit() - 0.5) * 4
                let dy = CGFloat(rng.nextUnit() - 0.5) * 6
                let angle = CGFloat(rng.nextUnit() - 0.5) * 0.18
                let c = CGPoint(x: s.renderBounds.midX, y: s.renderBounds.midY)
                let t = CGAffineTransform(translationX: -c.x, y: -c.y)
                    .concatenating(CGAffineTransform(rotationAngle: angle))
                    .concatenating(CGAffineTransform(translationX: c.x + dx, y: c.y + dy))
                s.transform = s.transform.concatenating(t)
                return s
            }
        default:
            break
        }
        return PKDrawing(strokes: result)
    }

    private func read(_ drawing: PKDrawing) async -> String {
        let rect = drawing.bounds.insetBy(dx: -8, dy: -8)
        return (try? await HandwritingRecognizer().recognise(drawing: drawing, rect: rect)) ?? ""
    }

    // MARK: The measurement

    struct Row {
        let fixture: Fixture
        let produced: String
        let cer: Double
        let wer: Double
        let criticalExpected: Int
        let criticalWrong: [String]
    }

    func testCorpusAccuracyBaseline() async throws {
        var rows: [Row] = []
        for fixture in Self.corpus {
            let produced = await read(drawing(for: fixture))
            let expectedCritical = Self.criticalTokens(fixture.text)
            let producedCritical = Set(Self.criticalTokens(produced))
            rows.append(Row(
                fixture: fixture,
                produced: produced,
                cer: Self.cer(produced, fixture.text),
                wer: Self.wer(produced, fixture.text),
                criticalExpected: expectedCritical.count,
                criticalWrong: expectedCritical.filter { !producedCritical.contains($0) }
            ))
        }

        // Report
        var lines = ["SYNTHETIC handwriting — pipeline regression baseline, not real-world accuracy.", ""]
        lines.append("id        | category    | CER   | WER   | expected → produced")
        for r in rows {
            let produced = r.produced.replacingOccurrences(of: "\n", with: " ⏎ ")
            let expected = r.fixture.text.replacingOccurrences(of: "\n", with: " ⏎ ")
            let flag = r.criticalWrong.isEmpty ? "" : "   ⚠︎ misread: \(r.criticalWrong.joined(separator: ", "))"
            lines.append(String(format: "%-9@ | %-11@ | %.2f  | %.2f  | %@ → %@%@",
                                r.fixture.id as NSString, r.fixture.category as NSString,
                                r.cer, r.wer, expected as NSString, produced as NSString, flag as NSString))
        }
        let meanCER = rows.map(\.cer).reduce(0, +) / Double(rows.count)
        let meanWER = rows.map(\.wer).reduce(0, +) / Double(rows.count)
        let criticalTotal = rows.map(\.criticalExpected).reduce(0, +)
        let criticalWrong = rows.map(\.criticalWrong.count).reduce(0, +)
        lines.append("")
        lines.append(String(format: "Mean CER %.3f · mean WER %.3f · critical tokens misread %d of %d",
                            meanCER, meanWER, criticalWrong, criticalTotal))
        var byCategory: [String: [Double]] = [:]
        for r in rows { byCategory[r.fixture.category, default: []].append(r.cer) }
        for (category, values) in byCategory.sorted(by: { $0.key < $1.key }) {
            lines.append(String(format: "  %-11@ mean CER %.3f (n=%d)", category as NSString,
                                values.reduce(0, +) / Double(values.count), values.count))
        }
        let report = lines.joined(separator: "\n")
        print(report)
        let attachment = XCTAttachment(string: report)
        attachment.name = "Handwriting corpus report"
        attachment.lifetime = .keepAlways
        add(attachment)

        // Floors, set from the measured baseline (see HANDOVER.md) with a
        // margin so synthesiser jitter does not flake, tight enough that a
        // real regression in render/flatten/Vision fails the build.
        XCTAssertLessThanOrEqual(meanCER, Self.maximumMeanCER, report)
        XCTAssertLessThanOrEqual(meanWER, Self.maximumMeanWER, report)
        XCTAssertLessThanOrEqual(criticalWrong, Self.maximumCriticalMisreads, report)
    }

    // Baseline thresholds — updated only with a measured reason.
    // 2026-10-09 (correction off): mean CER 0.088, WER 0.432, 1 critical misread.
    // 2026-10-11 (correction on, empty-reading fallback): mean CER 0.057,
    // WER 0.253, 0 of 9 critical tokens misread.
    static let maximumMeanCER = 0.075
    static let maximumMeanWER = 0.32
    static let maximumCriticalMisreads = 0

    // MARK: Meaning survives recognition

    /// What the reader meant, read from what Vision actually returned. A
    /// misread that does not change the date is harmless; one that loses or
    /// moves it is the failure that matters.
    func testDatesSurviveRecognition() async {
        let dated: [Fixture] = Self.corpus.filter {
            ["clean", "numbers", "small", "large", "slanted", "tight", "messy"].contains($0.category)
        }
        var lost: [String] = []
        var wrong: [String] = []
        var checked = 0
        for fixture in dated {
            let intended = NoteItemExtractor.extract(from: fixture.text)
            let intendedDate = intended.events.first?.startDate ?? intended.tasks.first?.dueDate
            guard let intendedDate else { continue }
            checked += 1
            let produced = await read(drawing(for: fixture))
            let read = NoteItemExtractor.extract(from: produced)
            let readDate = read.events.first?.startDate ?? read.tasks.first?.dueDate
            if let readDate, readDate != intendedDate {
                wrong.append("\(fixture.id): ‘\(fixture.text)’ read as ‘\(produced)’ → \(readDate) (meant \(intendedDate))")
            } else if readDate == nil {
                lost.append("\(fixture.id): ‘\(fixture.text)’ read as ‘\(produced)’ → \(readDate.map { "\($0)" } ?? "no date") (meant \(intendedDate))")
            }
        }
        let report = "Dated fixtures checked: \(checked); date lost: \(lost.count); WRONG date: \(wrong.count)\n"
            + (lost + wrong).joined(separator: "\n")
        print(report)
        let attachment = XCTAttachment(string: report)
        attachment.name = "Dates surviving recognition"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertGreaterThan(checked, 5)
        // A confidently wrong date is the failure that cannot be tolerated.
        XCTAssertTrue(wrong.isEmpty, report)
        // A lost date is measured against the baseline. Measured 2026-10-09
        // after the cue-word repair: 3 of 11 — two lines Vision genuinely
        // garbled ("G$9 am", "som omoit" at small size) and one whose words
        // were too damaged to pass the debris gate ("subm dt before 15 october").
        XCTAssertLessThanOrEqual(lost.count, 3, report)
    }

    // MARK: Inputs that must not become text

    func testDoodlesAndFaintMarksAreNotTurnedIntoActions() async {
        // Loops and zig-zags; whatever Vision makes of them, the extractor
        // must not make a task or an event out of it.
        var strokes: [PKStroke] = []
        for k in 0..<4 {
            let points = (0..<40).map { i -> PKStrokePoint in
                let t = Double(i) / 6
                return PKStrokePoint(
                    location: CGPoint(x: 120 + Double(k) * 90 + cos(t) * 30, y: 220 + sin(t * 1.7) * 30),
                    timeOffset: Double(i) * 0.01, size: CGSize(width: 3, height: 3),
                    opacity: 1, force: 0.6, azimuth: 1, altitude: 1)
            }
            strokes.append(PKStroke(ink: PKInk(.pen, color: .black),
                                    path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 0))))
        }
        let doodle = await read(PKDrawing(strokes: strokes))
        let result = NoteItemExtractor.extract(from: doodle)
        XCTAssertTrue(result.events.isEmpty, "A doodle read as ‘\(doodle)’ became an event")
        XCTAssertTrue(result.tasks.allSatisfy { $0.dueDate == nil }, "A doodle read as ‘\(doodle)’ became a dated task")
    }

    func testAnEmptyDrawingReadsAsNothing() async {
        let produced = await read(PKDrawing())
        XCTAssertEqual(produced, "")
    }
}

/// Small deterministic generator for the "messy" style.
struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func nextUnit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}
