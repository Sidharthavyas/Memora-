//
//  VisionHandwritingEngine.swift
//  Memora
//
//  Apple's recogniser, behind the common protocol.
//
//  This is an adapter and nothing more. The reading itself is done by
//  `HandwritingRecognizer`, which this project already shipped and which was
//  measured and tuned against a sample set: ink colour discarded in favour of
//  coverage, language stated rather than detected, language correction off
//  because a notebook is mostly names, render scale bounded to the range where
//  accuracy stops improving. None of that changes here.
//
//  It renders ink and reads pixels, because that is the only recognition API
//  Apple exposes. See the note in HandwritingRecognitionService about what
//  PencilKit does and does not provide.
//

import Foundation
import CoreGraphics
import PencilKit

struct VisionHandwritingEngine: HandwritingRecognizing {

    let engine: RecognitionEngine = .apple

    /// Held for the life of the engine, which is the life of the service.
    private let recognizer: HandwritingRecognizer

    init(recognizer: HandwritingRecognizer = HandwritingRecognizer()) {
        self.recognizer = recognizer
    }

    /// Always. Vision text recognition is part of the OS on every version
    /// Memora supports, needs no model download and works offline.
    func isAvailable() async -> Bool { true }

    func recognize(
        drawing: PKDrawing,
        context: HandwritingRecognitionContext
    ) async throws -> HandwritingRecognitionResult {
        // A region, when the caller knows one. The notebook always does: a
        // page holds many notes and reading all of them as one block would be
        // both slower and less accurate.
        let region = context.region ?? drawing.bounds
        let text = try await recognizer.recognise(drawing: drawing, rect: region, vocabulary: context.vocabulary)

        // Confidence is deliberately not reported. Vision buckets it (0.3,
        // 0.5, 1.0) and returns 1.0 for readings that are plainly wrong, so
        // surfacing it would invite the rest of the app to trust a number that
        // does not mean what it looks like.
        return HandwritingRecognitionResult(
            text: text,
            confidence: nil,
            engine: engine
        )
    }
}
