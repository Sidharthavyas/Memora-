//
//  HandwritingRecognizer.swift
//  Memora
//
//  Handwriting → text, with Vision.
//
//  Pipeline
//  --------
//      PKDrawing  →  rendered region  →  VNRecognizeTextRequest  →  text
//
//  The drawing is rendered rather than fed as stroke data because Vision's
//  text recogniser works on pixels. Rendering happens off the main thread, at
//  a resolution chosen for legibility rather than fidelity, and the source
//  drawing is never modified.
//
//  Everything about this is best-effort. Recognition can be partial, wrong or
//  absent, and none of those outcomes touch the handwriting. The original
//  PKDrawing remains the source of truth; recognised text is a disposable
//  cache that can be rebuilt at any time.
//

import Foundation
import Vision
import PencilKit
import UIKit

actor HandwritingRecognizer {

    enum RecognitionError: Error {
        case emptyRegion
        case renderFailed
        case visionUnavailable(String)
    }

    /// Smallest image, in pixels, worth handing to Vision.
    ///
    /// A fixed 2× render was fine for a paragraph and far too small for a
    /// three-letter name: "Sid" arrived as a 180×80 image and came back as
    /// nothing at all. Vision needs a text line tens of pixels tall before its
    /// language model has anything to work with, and a short word is exactly
    /// the case where there is no surrounding context to recover from.
    private let minimumRenderedHeight: CGFloat = 200

    /// Ceiling on either dimension. Rendering cost grows quadratically and
    /// there is no accuracy left to win past this.
    private let maximumRenderedEdge: CGFloat = 3_000

    /// Never render below this, however large the region.
    /// Measured, not guessed: a sweep over the sample set in
    /// `HandwritingRecognitionTests` found accuracy flat from 3× upward and
    /// slightly *worse* at 8×, where Vision starts reading paper texture.
    private let minimumRenderScale: CGFloat = 2.0
    private let maximumRenderScale: CGFloat = 3.0

    /// Confidence below which a reading is not worth keeping.
    ///
    /// Vision will hand back a string for almost any mark on a page. Writing
    /// down "Dex" because someone wrote "Sid" is worse than admitting the
    /// writing could not be read: the wrong text reaches search, the day's
    /// summary and the reader's tasks, and it is invisible until they notice
    /// their own notebook lying to them.
    /// Vision reports confidence in coarse buckets — 0.3, 0.5, 1.0 — and it is
    /// perfectly capable of being certain and wrong, so this is a floor on
    /// noise rather than a quality filter. Every reading that landed in the
    /// bottom bucket during tuning was wrong.
    private let minimumConfidence: Float = 0.35

    /// Recognises the text in a region of a drawing.
    ///
    /// Returns an empty string rather than throwing for the ordinary "nothing
    /// legible here" case, because that is not an error — the user may simply
    /// have drawn a diagram.
    func recognise(drawing: PKDrawing, rect: CGRect) async throws -> String {
        guard !drawing.strokes.isEmpty, rect.width > 1, rect.height > 1 else {
            throw RecognitionError.emptyRegion
        }

        // Pad the region so ascenders and descenders at the edges aren't
        // clipped, and so Vision has quiet margin to find the baseline in.
        // Proportional to the writing: a fixed 12 units is generous around
        // small text and a hairline around a large hand.
        let padding = max(24, min(rect.height, NotebookGeometry.ruleHeight) * 0.45)
        let padded = rect.insetBy(dx: -padding, dy: -padding)
        let scale = renderScale(for: padded)
        let image = drawing.image(from: padded, scale: scale)

        guard let cgImage = image.cgImage else {
            throw RecognitionError.renderFailed
        }

        // Ink colour is a preference, not a recognition setting. Flattening
        // the *colour* made the same strokes read differently in blue and in
        // black, and made the near-white ink of the dark page vanish entirely
        // against the white background. Take coverage instead.
        guard let mask = Self.inkCoverage(of: cgImage) else {
            throw RecognitionError.renderFailed
        }

        return try await performRequest(on: mask, regionHeight: padded.height)
    }

    /// Enough pixels for a short word, bounded for a long page.
    private func renderScale(for rect: CGRect) -> CGFloat {
        let height = max(rect.height, 1)
        var scale = max(minimumRenderScale, minimumRenderedHeight / height)
        let longestEdge = max(rect.width, height)
        scale = min(scale, maximumRenderedEdge / max(longestEdge, 1))
        return min(max(scale, 1), maximumRenderScale)
    }

    private func performRequest(on cgImage: CGImage, regionHeight: CGFloat) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let minimumConfidence = self.minimumConfidence
            let request = VNRecognizeTextRequest { request, error in
                if let error {
                    continuation.resume(throwing: RecognitionError.visionUnavailable(error.localizedDescription))
                    return
                }
                let observations = (request.results as? [VNRecognizedTextObservation]) ?? []
                let lines = observations.compactMap { observation -> String? in
                    guard let best = observation.topCandidates(1).first else { return nil }
                    // Drop a reading Vision is not really making. See
                    // `minimumConfidence`: silence is more honest than "Dex".
                    guard best.confidence >= minimumConfidence else { return nil }
                    return best.string
                }
                continuation.resume(returning: lines.joined(separator: "\n"))
            }

            // Accurate is the only level worth using for handwriting. `.fast`
            // is tuned for printed text and produces noise on cursive.
            request.recognitionLevel = .accurate

            // Off, deliberately, and this is the setting that fixes the
            // reader's actual complaint.
            //
            // Language correction maps what Vision saw onto words a language
            // model expects, which is the right trade for prose and the wrong
            // one for a notebook: it is mostly names, places and shorthand.
            // "Nidhi" has no dictionary form to be corrected towards, so
            // correction confidently supplies a nearby word instead. Measured
            // over the sample set, turning it off moved mean similarity from
            // 0.66 to 0.78 — and the samples include ordinary sentences, so
            // this is not a trade of prose accuracy for names.
            request.usesLanguageCorrection = false

            // Say the language rather than letting Vision guess it. On a long
            // sentence detection lands on English anyway; on a two-word note
            // it has almost nothing to go on, and a wrong guess turns a name
            // into another alphabet's nearest match.
            request.automaticallyDetectsLanguage = false
            request.recognitionLanguages = Self.preferredLanguages

            // Low, and deliberately not adaptive. Sweeping this changed
            // nothing measurable between 0.008 and 0.03, while a high value
            // computed per region silently dropped whole short words — the
            // worst possible failure for a notebook.
            request.minimumTextHeight = 0.02
            _ = regionHeight

            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
            do {
                try handler.perform([request])
            } catch {
                continuation.resume(throwing: RecognitionError.visionUnavailable(error.localizedDescription))
            }
        }
    }

    /// English first, then whatever else the reader actually writes in, as
    /// long as Vision supports it. Asking for an unsupported language throws,
    /// so the list is filtered against what this OS build can do.
    private static let preferredLanguages: [String] = {
        // Asked of a request configured exactly like the one that will run.
        //
        // This used to call the class method and pin it to revision 3, while
        // the request in `performRequest` sets no revision and therefore uses
        // whatever the OS considers newest. Two different revisions can
        // support two different language sets, so the filter below was capable
        // of removing a language the recogniser would actually have accepted.
        // Asking the instance removes both the mismatch and the deprecation.
        let probe = VNRecognizeTextRequest()
        probe.recognitionLevel = .accurate
        let supported = Set((try? probe.supportedRecognitionLanguages()) ?? ["en-US"])
        var wanted = ["en-US"]
        for language in Locale.preferredLanguages.prefix(3) where !wanted.contains(language) {
            wanted.append(language)
        }
        let filtered = wanted.filter { supported.contains($0) }
        return filtered.isEmpty ? ["en-US"] : filtered
    }()

    /// Turns rendered ink of any colour into black-on-white coverage.
    ///
    /// PencilKit renders ink on transparency. Compositing that onto white
    /// keeps the ink's *colour*, which Vision then has to read through: pale
    /// ink came out faint, a highlighter came out as a wash, and the near-white
    /// ink of the dark page disappeared completely. What matters for reading
    /// handwriting is where the pen went, not what colour it was — so this
    /// keeps the alpha channel and throws the colour away.
    static func inkCoverage(of image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }

        let count = width * height
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 1)
        defer { buffer.deallocate() }
        buffer.initializeMemory(as: UInt8.self, repeating: 0, count: count)

        // Pass one: draw into an alpha-only bitmap. Colour is discarded by the
        // context itself; what lands in the buffer is pure coverage.
        guard let alphaContext = CGContext(
            data: buffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        ) else { return nil }
        alphaContext.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Pass two: invert in place, so ink becomes black and paper white.
        let bytes = buffer.assumingMemoryBound(to: UInt8.self)
        for index in 0..<count {
            bytes[index] = 255 &- bytes[index]
        }

        // The same buffer, now read as grey with no alpha channel at all.
        guard let grayContext = CGContext(
            data: buffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        return grayContext.makeImage()
    }
}
