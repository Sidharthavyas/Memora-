//
//  DigitalInkHandwritingEngine.swift
//  Memora
//
//  Google ML Kit Digital Ink, reading the strokes themselves.
//
//  ⚠️  UNVERIFIED AGAINST A COMPILER.
//
//  The ML Kit dependency is not in this project (see the report accompanying
//  this change: Memora uses no dependency manager at all today, and ML Kit for
//  iOS is distributed through CocoaPods). Everything below is written against
//  ML Kit's documented Digital Ink API, but it has never been compiled, because
//  there is nothing here to compile it against. The whole file is behind
//  `#if canImport(MLKitDigitalInkRecognition)`, so the project builds exactly
//  as it does now until the pod is added — and the moment it is added, this is
//  the file to compile first and correct if any signature has moved.
//
//  Why strokes rather than pixels
//  ------------------------------
//  Digital Ink recognises the *gesture* of writing: the order strokes were
//  made in, the direction each one travelled, how they were timed. That is
//  information a rendered image throws away, and it is exactly the information
//  that separates a hurried "Nidhi" from a hurried "nahd". This engine
//  therefore converts PencilKit strokes directly and never rasterises.
//

#if canImport(MLKitDigitalInkRecognition)

import Foundation
import CoreGraphics
import PencilKit
import MLKitDigitalInkRecognition
#if canImport(MLKitCommon)
import MLKitCommon
#endif

actor DigitalInkHandwritingEngine: HandwritingRecognizing {

    nonisolated let engine: RecognitionEngine = .googleDigitalInk

    /// One recogniser, built once and kept. Re-creating it per region is the
    /// cost this layer exists to avoid.
    private var recognizer: DigitalInkRecognizer?
    private var model: DigitalInkRecognitionModel?
    private var languageTag: String?

    /// Set once a download has been asked for, so a device that is offline or
    /// short of space does not queue a request on every pen lift.
    private var hasRequestedDownload = false

    /// Points sampled along each stroke. Dense enough to keep the shape of a
    /// letter, sparse enough that a page of writing is not a million points.
    private let samplingDistance: CGFloat = 2.0

    // MARK: - Availability

    /// True only when a model for the chosen language is already on the
    /// device. A model that is still downloading is not an error and not a
    /// failure: this engine simply says "not yet", the service moves on to
    /// Vision, and the next pass picks this one up.
    func isAvailable() async -> Bool {
        guard let model = await ensureModel(for: HandwritingRecognitionContext.defaultLanguages) else {
            return false
        }
        let manager = ModelManager.modelManager()
        if manager.isModelDownloaded(model) { return true }
        requestDownloadIfNeeded(model)
        return false
    }

    // MARK: - Reading

    func recognize(
        drawing: PKDrawing,
        context: HandwritingRecognitionContext
    ) async throws -> HandwritingRecognitionResult {
        let region = context.region ?? drawing.bounds
        guard region.width > 1, region.height > 1 else {
            return .empty(engine: engine)
        }

        guard
            let model = await ensureModel(for: context.languages),
            ModelManager.modelManager().isModelDownloaded(model),
            let recognizer = await ensureRecognizer(for: model)
        else {
            return .empty(engine: engine)
        }

        let ink = Self.ink(from: drawing, in: region, samplingDistance: samplingDistance)
        guard !ink.strokes.isEmpty else { return .empty(engine: engine) }

        // Documented context: what was written just before, and how big the
        // writing area is. Both measurably help a stroke recogniser decide
        // between letters that differ only in proportion.
        let recognitionContext = RecognitionContext(
            preContext: context.previousText ?? "",
            writingArea: WritingArea(width: Float(region.width), height: Float(region.height))
        )

        let candidates: [RecognitionCandidate] = try await withCheckedThrowingContinuation { continuation in
            recognizer.recognize(ink: ink, context: recognitionContext) { result, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                continuation.resume(returning: result?.candidates ?? [])
            }
        }

        guard let best = candidates.first else { return .empty(engine: engine) }
        return HandwritingRecognitionResult(
            text: best.text,
            confidence: best.score.map { Double(truncating: $0) },
            engine: engine
        )
    }

    // MARK: - Model and recogniser lifetime

    private func ensureModel(for languages: [String]) async -> DigitalInkRecognitionModel? {
        // Only ever one language model at a time, and only one the device
        // actually asked for. Downloading every language ML Kit offers would
        // cost the reader hundreds of megabytes for writing they will never do.
        guard let tag = languages.lazy.compactMap({ tag -> String? in
            DigitalInkRecognitionModelIdentifier(forLanguageTag: tag) != nil ? tag : nil
        }).first else { return nil }

        if let model, languageTag == tag { return model }

        guard let identifier = DigitalInkRecognitionModelIdentifier(forLanguageTag: tag) else {
            return nil
        }
        let model = DigitalInkRecognitionModel(modelIdentifier: identifier)
        self.model = model
        self.languageTag = tag
        // The recogniser belongs to a model; a new model needs a new one.
        self.recognizer = nil
        self.hasRequestedDownload = false
        return model
    }

    private func ensureRecognizer(for model: DigitalInkRecognitionModel) async -> DigitalInkRecognizer? {
        if let recognizer { return recognizer }
        let options = DigitalInkRecognizerOptions(model: model)
        let recognizer = DigitalInkRecognizer.digitalInkRecognizer(options: options)
        self.recognizer = recognizer
        return recognizer
    }

    private func requestDownloadIfNeeded(_ model: DigitalInkRecognitionModel) {
        guard !hasRequestedDownload else { return }
        hasRequestedDownload = true
        let conditions = ModelDownloadConditions(
            allowsCellularAccess: false,
            allowsBackgroundDownloading: true
        )
        ModelManager.modelManager().download(model, conditions: conditions)
        Log.info(Log.ocr, "digital ink model download requested")
    }

    // MARK: - PencilKit → Ink

    /// Converts the strokes inside `region` into ML Kit's ink.
    ///
    /// Coordinates are translated so the region's top-left is the origin, and
    /// the region's size is what the writing area describes — which is the
    /// coordinate space ML Kit's documentation asks for.
    ///
    /// Timestamps matter to a stroke recogniser, so real ones are used where
    /// PencilKit has them: each stroke's creation date plus the per-point time
    /// offset. Where a drawing carries no usable dates (imported or synthesised
    /// ink), a monotonic synthetic clock keeps the ordering correct rather than
    /// handing the recogniser points that all claim to have happened at once.
    nonisolated static func ink(
        from drawing: PKDrawing,
        in region: CGRect,
        samplingDistance: CGFloat
    ) -> Ink {
        var strokes: [Ink.Stroke] = []
        var syntheticClockMilliseconds = 0

        let epoch = drawing.strokes
            .map(\.path.creationDate)
            .min()?
            .timeIntervalSince1970

        for stroke in drawing.strokes {
            // Only what the caller asked to read. A page is many notes.
            guard stroke.renderBounds.intersects(region) else { continue }

            var points: [Ink.Point] = []
            let strokeStart = epoch.map {
                (stroke.path.creationDate.timeIntervalSince1970 - $0) * 1000
            }

            for point in stroke.path.interpolatedPoints(by: .distance(samplingDistance)) {
                // PencilKit keeps a per-stroke transform; ignoring it puts
                // moved or rotated ink in the wrong place.
                let location = point.location.applying(stroke.transform)
                let time: Int
                if let strokeStart {
                    time = Int(strokeStart + point.timeOffset * 1000)
                } else {
                    syntheticClockMilliseconds += 8
                    time = syntheticClockMilliseconds
                }
                points.append(
                    Ink.Point(
                        x: Float(location.x - region.minX),
                        y: Float(location.y - region.minY),
                        t: time
                    )
                )
            }

            // A single point is a dot, not a stroke ML Kit can read.
            guard points.count > 1 else { continue }
            strokes.append(Ink.Stroke(points: points))
        }

        return Ink(strokes: strokes)
    }
}

#endif
