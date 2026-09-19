//
//  HandwritingSynthesizer.swift
//  Memora
//
//  Turns a string into plausible handwriting as real PencilKit strokes.
//
//  Why this exists
//  ---------------
//  The approved prototype ships with a notebook that already has writing in
//  it, drawn by a single-stroke glyph table. A native app that shipped with an
//  *empty* notebook would be a worse product on first launch and would make
//  half the approved screens un-demonstrable.
//
//  So the seed notebook is written the same way, except the output here is a
//  genuine `PKDrawing` of `PKStroke`s with pressure, azimuth and timing — not
//  an image, not a simulation. Everything downstream treats it exactly like
//  the user's own ink: it is erasable, selectable with the lasso, it renders
//  through the same pipeline, and Vision reads it as handwriting.
//
//  This file is only ever used by `SeedData`. Nothing in the writing path
//  calls it.
//

import UIKit
import PencilKit

struct HandwritingSynthesizer {

    /// Baseline metrics, in notebook units.
    private let xHeight: CGFloat = 20
    private let ascender: CGFloat = 15
    private let descender: CGFloat = 12
    /// Average advance for one character.
    private let advance: CGFloat = 15.5
    private let spaceAdvance: CGFloat = 11
    private let wordSpacing: CGFloat = 3

    /// Deterministic jitter, so a seeded notebook looks the same every launch
    /// and tests can assert on it.
    private var seed: UInt64

    init(seed: UInt64 = 0x5EED_1234) {
        self.seed = seed
    }

    // MARK: - Public

    /// Writes `text` starting at `origin`, wrapping to the ruled lines.
    ///
    /// - Parameters:
    ///   - text: what to write. `\n` forces a new line.
    ///   - origin: top-left of the first line's x-height box, in notebook units.
    ///   - width: how wide the writing may run before wrapping.
    ///   - scale: 1 is body handwriting; use ~1.5 for a heading.
    /// - Returns: strokes, and the total vertical extent used.
    mutating func write(
        _ text: String,
        origin: CGPoint,
        width: CGFloat,
        scale: CGFloat = 1,
        ink: UIColor = UIColor(red: 0.114, green: 0.114, blue: 0.122, alpha: 1),
        widthMultiplier: CGFloat = 1
    ) -> (strokes: [PKStroke], height: CGFloat) {

        let lineHeight = NotebookGeometry.ruleHeight
        var strokes: [PKStroke] = []
        var cursor = origin
        var timestamp: TimeInterval = 0

        for line in wrap(text, width: width, scale: scale) {
            cursor.x = origin.x
            for character in line {
                if character == " " {
                    cursor.x += spaceAdvance * scale + wordSpacing * scale
                    continue
                }
                let advanceUsed = advance * scale * widthAdjustment(for: character)
                if let stroke = stroke(
                    for: character,
                    at: cursor,
                    scale: scale,
                    ink: ink,
                    startTime: timestamp,
                    widthMultiplier: widthMultiplier
                ) {
                    strokes.append(stroke)
                }
                timestamp += 0.09
                cursor.x += advanceUsed
            }
            cursor.y += lineHeight
            timestamp += 0.22
        }

        return (strokes, cursor.y - origin.y)
    }

    // MARK: - Wrapping

    private func wrap(_ text: String, width: CGFloat, scale: CGFloat) -> [String] {
        var lines: [String] = []
        for paragraph in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var current = ""
            var currentWidth: CGFloat = 0
            for word in paragraph.split(separator: " ") {
                let wordWidth = CGFloat(word.count) * advance * scale
                if currentWidth + wordWidth > width, !current.isEmpty {
                    lines.append(current)
                    current = String(word)
                    currentWidth = wordWidth
                } else {
                    if current.isEmpty {
                        current = String(word)
                        currentWidth = wordWidth
                    } else {
                        current += " " + word
                        currentWidth += spaceAdvance * scale + wordWidth
                    }
                }
            }
            lines.append(current)
        }
        return lines
    }

    /// Narrow letters take less room, wide letters more.
    private func widthAdjustment(for character: Character) -> CGFloat {
        switch character {
        case "i", "l", "j", "t", "f", "r", ".", ",", "'", "!", ":", ";", "|":
            return 0.55
        case "m", "w", "M", "W":
            return 1.4
        case "A"..."Z":
            return 1.15
        default:
            return 1
        }
    }

    // MARK: - Glyphs

    /// One glyph, as a single continuous stroke.
    ///
    /// The paths are the approved prototype's single-stroke table, expressed
    /// in the x-height box and then converted to a pressure-varying
    /// `PKStroke`. Cursive joins are approximated by starting each glyph at
    /// the baseline, which is what makes the result read as handwriting
    /// rather than as printing.
    private mutating func stroke(
        for character: Character,
        at position: CGPoint,
        scale: CGFloat,
        ink: UIColor,
        startTime: TimeInterval,
        widthMultiplier: CGFloat
    ) -> PKStroke? {

        guard let unitPoints = Self.glyphs[Character(character.lowercased())]
                ?? Self.glyphs[character] else { return nil }
        guard unitPoints.count > 1 else { return nil }

        let isUpper = character.isUppercase
        let glyphScale = scale * (isUpper ? 1.35 : 1)

        // Per-glyph jitter: baseline drift, slant, and size.
        let drift = nextJitter() * 1.6 * scale
        let slant = 0.13 + nextJitter() * 0.05
        let sizeWobble = 1 + nextJitter() * 0.06

        var controlPoints: [PKStrokePoint] = []
        var time = startTime

        // Resample the polyline so the stroke has enough points to render a
        // smooth, pressure-varying line.
        let densified = Self.densify(unitPoints, segmentsPerEdge: 4)

        for (index, unit) in densified.enumerated() {
            let progress = CGFloat(index) / CGFloat(max(densified.count - 1, 1))

            // Unit space: x 0…1 across the advance, y 0 at baseline, 1 at
            // x-height, negative into the descender.
            let height = xHeight * glyphScale * sizeWobble
            var x = position.x + unit.x * advance * glyphScale * 0.82
            let y = position.y + xHeight * scale - unit.y * height + drift

            // Forward slant, applied about the baseline.
            x += (position.y + xHeight * scale - y) * slant

            // Pressure: light at the entry and exit, firm in the middle, which
            // is how a real nib loads.
            let pressure = 0.42 + 0.5 * sin(progress * .pi) + nextJitter() * 0.05

            controlPoints.append(
                PKStrokePoint(
                    location: CGPoint(x: x, y: y),
                    timeOffset: time,
                    size: CGSize(
                        width: 2.6 * scale * widthMultiplier,
                        height: 2.6 * scale * widthMultiplier
                    ),
                    opacity: 1,
                    force: max(0.15, min(1, pressure)),
                    azimuth: 1.15,
                    altitude: 1.02
                )
            )
            time += 0.006
        }

        let path = PKStrokePath(controlPoints: controlPoints, creationDate: Date(timeIntervalSince1970: 0))
        let inkStroke = PKInk(.pen, color: ink)
        return PKStroke(ink: inkStroke, path: path)
    }

    /// Cheap deterministic noise in -1…1. xorshift, so no dependency on the
    /// platform's random generator and identical results on every device.
    private mutating func nextJitter() -> CGFloat {
        seed ^= seed << 13
        seed ^= seed >> 7
        seed ^= seed << 17
        let normalised = CGFloat(seed % 2000) / 1000 - 1
        return normalised
    }

    /// Inserts intermediate points along each edge so the rendered stroke is
    /// smooth rather than faceted.
    private static func densify(_ points: [CGPoint], segmentsPerEdge: Int) -> [CGPoint] {
        guard points.count > 1, segmentsPerEdge > 1 else { return points }
        var out: [CGPoint] = [points[0]]
        for index in 1..<points.count {
            let a = points[index - 1]
            let b = points[index]
            for step in 1...segmentsPerEdge {
                let t = CGFloat(step) / CGFloat(segmentsPerEdge)
                // Ease the interpolation so corners round off slightly.
                let eased = t * t * (3 - 2 * t)
                out.append(CGPoint(x: a.x + (b.x - a.x) * eased, y: a.y + (b.y - a.y) * eased))
            }
        }
        return out
    }

    /// The single-stroke glyph table, in unit space: x 0…1 left to right,
    /// y 0 at the baseline, 1 at the x-height, up to ~1.6 for ascenders and
    /// down to ~-0.5 for descenders.
    private static let glyphs: [Character: [CGPoint]] = [
        "a": [.init(x: 0.9, y: 0.95), .init(x: 0.35, y: 1.0), .init(x: 0.05, y: 0.55),
              .init(x: 0.3, y: 0.02), .init(x: 0.8, y: 0.1), .init(x: 0.9, y: 0.6),
              .init(x: 0.88, y: 0.0), .init(x: 1.0, y: 0.2)],
        "b": [.init(x: 0.1, y: 1.62), .init(x: 0.12, y: 0.1), .init(x: 0.45, y: 0.0),
              .init(x: 0.85, y: 0.3), .init(x: 0.6, y: 0.75), .init(x: 0.15, y: 0.55),
              .init(x: 0.95, y: 0.2)],
        "c": [.init(x: 0.92, y: 0.85), .init(x: 0.45, y: 1.0), .init(x: 0.06, y: 0.5),
              .init(x: 0.4, y: 0.0), .init(x: 0.95, y: 0.18)],
        "d": [.init(x: 0.92, y: 1.62), .init(x: 0.85, y: 0.05), .init(x: 0.95, y: 0.25),
              .init(x: 0.5, y: 1.0), .init(x: 0.06, y: 0.5), .init(x: 0.45, y: 0.0),
              .init(x: 0.95, y: 0.2)],
        "e": [.init(x: 0.1, y: 0.5), .init(x: 0.85, y: 0.62), .init(x: 0.6, y: 1.0),
              .init(x: 0.12, y: 0.6), .init(x: 0.35, y: 0.0), .init(x: 0.95, y: 0.22)],
        "f": [.init(x: 0.85, y: 1.6), .init(x: 0.4, y: 1.55), .init(x: 0.35, y: -0.4),
              .init(x: 0.1, y: -0.45), .init(x: 0.05, y: 0.7), .init(x: 0.8, y: 0.72)],
        "g": [.init(x: 0.9, y: 0.9), .init(x: 0.4, y: 1.0), .init(x: 0.06, y: 0.55),
              .init(x: 0.4, y: 0.0), .init(x: 0.88, y: 0.35), .init(x: 0.82, y: -0.35),
              .init(x: 0.35, y: -0.45), .init(x: 0.15, y: -0.3)],
        "h": [.init(x: 0.1, y: 1.62), .init(x: 0.12, y: 0.05), .init(x: 0.2, y: 0.7),
              .init(x: 0.55, y: 1.0), .init(x: 0.9, y: 0.6), .init(x: 0.92, y: 0.0),
              .init(x: 1.0, y: 0.2)],
        "i": [.init(x: 0.4, y: 0.95), .init(x: 0.42, y: 0.05), .init(x: 0.7, y: 0.25),
              .init(x: 0.42, y: 1.32)],
        "j": [.init(x: 0.55, y: 0.95), .init(x: 0.5, y: -0.3), .init(x: 0.15, y: -0.45),
              .init(x: 0.05, y: -0.25)],
        "k": [.init(x: 0.1, y: 1.62), .init(x: 0.12, y: 0.0), .init(x: 0.14, y: 0.45),
              .init(x: 0.9, y: 0.98), .init(x: 0.3, y: 0.38), .init(x: 0.95, y: 0.0)],
        "l": [.init(x: 0.35, y: 1.62), .init(x: 0.38, y: 0.12), .init(x: 0.85, y: 0.22)],
        "m": [.init(x: 0.04, y: 0.95), .init(x: 0.06, y: 0.0), .init(x: 0.12, y: 0.8),
              .init(x: 0.4, y: 0.95), .init(x: 0.5, y: 0.0), .init(x: 0.56, y: 0.8),
              .init(x: 0.85, y: 0.95), .init(x: 0.95, y: 0.0), .init(x: 1.0, y: 0.2)],
        "n": [.init(x: 0.08, y: 0.95), .init(x: 0.1, y: 0.0), .init(x: 0.18, y: 0.8),
              .init(x: 0.6, y: 0.95), .init(x: 0.9, y: 0.6), .init(x: 0.92, y: 0.0),
              .init(x: 1.0, y: 0.2)],
        "o": [.init(x: 0.5, y: 1.0), .init(x: 0.08, y: 0.6), .init(x: 0.4, y: 0.0),
              .init(x: 0.9, y: 0.4), .init(x: 0.6, y: 0.98), .init(x: 0.98, y: 0.75)],
        "p": [.init(x: 0.08, y: 0.95), .init(x: 0.06, y: -0.45), .init(x: 0.12, y: 0.35),
              .init(x: 0.5, y: 1.0), .init(x: 0.9, y: 0.6), .init(x: 0.55, y: 0.05),
              .init(x: 0.15, y: 0.25)],
        "q": [.init(x: 0.9, y: 0.9), .init(x: 0.4, y: 1.0), .init(x: 0.06, y: 0.5),
              .init(x: 0.45, y: 0.0), .init(x: 0.88, y: 0.5), .init(x: 0.9, y: -0.45),
              .init(x: 1.0, y: -0.2)],
        "r": [.init(x: 0.15, y: 0.95), .init(x: 0.18, y: 0.0), .init(x: 0.22, y: 0.62),
              .init(x: 0.6, y: 1.0), .init(x: 0.92, y: 0.82)],
        "s": [.init(x: 0.9, y: 0.9), .init(x: 0.4, y: 1.0), .init(x: 0.2, y: 0.72),
              .init(x: 0.75, y: 0.42), .init(x: 0.85, y: 0.15), .init(x: 0.3, y: 0.0),
              .init(x: 0.1, y: 0.2)],
        "t": [.init(x: 0.45, y: 1.5), .init(x: 0.42, y: 0.15), .init(x: 0.85, y: 0.25),
              .init(x: 0.12, y: 0.85), .init(x: 0.8, y: 0.9)],
        "u": [.init(x: 0.08, y: 0.95), .init(x: 0.1, y: 0.2), .init(x: 0.45, y: 0.0),
              .init(x: 0.88, y: 0.28), .init(x: 0.9, y: 0.95), .init(x: 0.92, y: 0.05),
              .init(x: 1.0, y: 0.25)],
        "v": [.init(x: 0.05, y: 0.95), .init(x: 0.48, y: 0.0), .init(x: 0.92, y: 0.95),
              .init(x: 1.0, y: 0.7)],
        "w": [.init(x: 0.02, y: 0.95), .init(x: 0.25, y: 0.0), .init(x: 0.5, y: 0.72),
              .init(x: 0.72, y: 0.0), .init(x: 0.95, y: 0.95), .init(x: 1.0, y: 0.7)],
        "x": [.init(x: 0.08, y: 0.95), .init(x: 0.9, y: 0.0), .init(x: 0.5, y: 0.45),
              .init(x: 0.12, y: 0.05), .init(x: 0.92, y: 0.92)],
        "y": [.init(x: 0.06, y: 0.95), .init(x: 0.45, y: 0.15), .init(x: 0.88, y: 0.95),
              .init(x: 0.6, y: -0.3), .init(x: 0.2, y: -0.45), .init(x: 0.08, y: -0.28)],
        "z": [.init(x: 0.08, y: 0.92), .init(x: 0.88, y: 0.9), .init(x: 0.12, y: 0.05),
              .init(x: 0.92, y: 0.02), .init(x: 1.0, y: 0.2)],

        "0": [.init(x: 0.5, y: 1.5), .init(x: 0.1, y: 0.75), .init(x: 0.45, y: 0.0),
              .init(x: 0.9, y: 0.7), .init(x: 0.5, y: 1.48)],
        "1": [.init(x: 0.2, y: 1.2), .init(x: 0.5, y: 1.5), .init(x: 0.48, y: 0.05),
              .init(x: 0.85, y: 0.08)],
        "2": [.init(x: 0.1, y: 1.25), .init(x: 0.5, y: 1.5), .init(x: 0.85, y: 1.1),
              .init(x: 0.15, y: 0.05), .init(x: 0.92, y: 0.02)],
        "3": [.init(x: 0.12, y: 1.35), .init(x: 0.7, y: 1.45), .init(x: 0.45, y: 0.8),
              .init(x: 0.85, y: 0.5), .init(x: 0.5, y: 0.0), .init(x: 0.1, y: 0.18)],
        "4": [.init(x: 0.72, y: 1.5), .init(x: 0.08, y: 0.42), .init(x: 0.95, y: 0.4),
              .init(x: 0.7, y: 0.55), .init(x: 0.72, y: 0.0)],
        "5": [.init(x: 0.88, y: 1.5), .init(x: 0.25, y: 1.48), .init(x: 0.2, y: 0.85),
              .init(x: 0.7, y: 0.8), .init(x: 0.85, y: 0.35), .init(x: 0.35, y: 0.0),
              .init(x: 0.1, y: 0.15)],
        "6": [.init(x: 0.85, y: 1.45), .init(x: 0.25, y: 0.95), .init(x: 0.12, y: 0.3),
              .init(x: 0.6, y: 0.0), .init(x: 0.88, y: 0.4), .init(x: 0.35, y: 0.6),
              .init(x: 0.15, y: 0.42)],
        "7": [.init(x: 0.08, y: 1.48), .init(x: 0.9, y: 1.5), .init(x: 0.35, y: 0.0)],
        "8": [.init(x: 0.7, y: 1.45), .init(x: 0.25, y: 1.2), .init(x: 0.8, y: 0.75),
              .init(x: 0.85, y: 0.3), .init(x: 0.4, y: 0.0), .init(x: 0.1, y: 0.4),
              .init(x: 0.7, y: 0.85), .init(x: 0.75, y: 1.4)],
        "9": [.init(x: 0.85, y: 0.9), .init(x: 0.3, y: 1.05), .init(x: 0.2, y: 1.4),
              .init(x: 0.75, y: 1.5), .init(x: 0.88, y: 0.9), .init(x: 0.8, y: 0.0),
              .init(x: 0.35, y: 0.05)],

        ".": [.init(x: 0.4, y: 0.06), .init(x: 0.5, y: 0.0), .init(x: 0.45, y: 0.1)],
        ",": [.init(x: 0.45, y: 0.12), .init(x: 0.4, y: -0.2), .init(x: 0.25, y: -0.3)],
        "-": [.init(x: 0.1, y: 0.5), .init(x: 0.9, y: 0.52)],
        "—": [.init(x: 0.0, y: 0.5), .init(x: 1.0, y: 0.52)],
        "'": [.init(x: 0.5, y: 1.5), .init(x: 0.42, y: 1.1)],
        "’": [.init(x: 0.5, y: 1.5), .init(x: 0.42, y: 1.1)],
        "?": [.init(x: 0.15, y: 1.3), .init(x: 0.5, y: 1.55), .init(x: 0.85, y: 1.2),
              .init(x: 0.5, y: 0.75), .init(x: 0.5, y: 0.45), .init(x: 0.5, y: 0.05)],
        "!": [.init(x: 0.5, y: 1.5), .init(x: 0.48, y: 0.35), .init(x: 0.48, y: 0.02)],
        ":": [.init(x: 0.45, y: 0.8), .init(x: 0.5, y: 0.72), .init(x: 0.47, y: 0.14),
              .init(x: 0.5, y: 0.05)],
        "(": [.init(x: 0.75, y: 1.5), .init(x: 0.3, y: 0.75), .init(x: 0.75, y: -0.2)],
        ")": [.init(x: 0.25, y: 1.5), .init(x: 0.7, y: 0.75), .init(x: 0.25, y: -0.2)],
        "£": [.init(x: 0.85, y: 1.35), .init(x: 0.4, y: 1.5), .init(x: 0.3, y: 0.1),
              .init(x: 0.9, y: 0.05), .init(x: 0.1, y: 0.55), .init(x: 0.8, y: 0.58)],
        "$": [.init(x: 0.85, y: 1.3), .init(x: 0.3, y: 1.35), .init(x: 0.75, y: 0.75),
              .init(x: 0.85, y: 0.35), .init(x: 0.25, y: 0.25), .init(x: 0.5, y: 1.55),
              .init(x: 0.5, y: -0.15)],
        "/": [.init(x: 0.1, y: 0.0), .init(x: 0.9, y: 1.5)],
        "&": [.init(x: 0.9, y: 0.0), .init(x: 0.2, y: 1.1), .init(x: 0.55, y: 1.5),
              .init(x: 0.7, y: 1.0), .init(x: 0.1, y: 0.35), .init(x: 0.45, y: 0.0),
              .init(x: 0.95, y: 0.45)],
        "+": [.init(x: 0.1, y: 0.55), .init(x: 0.9, y: 0.55), .init(x: 0.5, y: 0.55),
              .init(x: 0.5, y: 1.0), .init(x: 0.5, y: 0.1)]
    ]
}
