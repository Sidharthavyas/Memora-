//
//  HandwritingRecognitionService.swift
//  Memora
//
//  The router. The one place in Memora that knows which handwriting engine
//  ran, and the one place the OS decision is made.
//
//  Ordering
//  --------
//  Engines are tried in order until one returns usable text. The order is
//  built once, in `defaultEngines()`, and nowhere else in the app may branch
//  on OS version for recognition.
//
//  What the order is *today*, and why
//  ----------------------------------
//  The intended design is "the platform's own stroke recogniser where the OS
//  has one, Google ML Kit Digital Ink where it does not". Half of that is not
//  yet implementable, and the reason is worth writing down rather than
//  discovering again in six months:
//
//    * PencilKit has no handwriting-recognition API. In the iOS 26.5 SDK the
//      framework ships PKCanvasView, PKDrawing, PKStroke, the tools and the
//      tool picker — and exactly one thing with "recognizer" in its name,
//      `PKCanvasView.drawingGestureRecognizer`, which is a UIGestureRecognizer
//      for *input*. There is no PKStrokeRecognizer to call.
//    * An API that does not exist in the SDK you build against cannot be
//      called behind `if #available`, because the symbol has to be there to
//      link. So this cannot be written speculatively either.
//
//  The insertion point for it is marked below. When Apple ships a stroke
//  recogniser, adding it is one engine file and one line here — which is the
//  entire point of this layer.
//
//  So the chain resolves as:
//
//      Google ML Kit Digital Ink   (strokes, if the dependency is present)
//          ↓ unavailable, fails, or returns nothing
//      Apple Vision                (rendered ink — always available)
//
//  Recognition never throws at this boundary. A notebook that stops working
//  because a recogniser had a bad day is a worse product than one that
//  quietly says it could not read a line.
//

import Foundation
import PencilKit

actor HandwritingRecognitionService {

    private let engines: [any HandwritingRecognizing]

    /// Engines are held for the life of the service. Initialising a recogniser
    /// per stroke is exactly the cost this app cannot pay.
    init(engines: [any HandwritingRecognizing]? = nil) {
        self.engines = engines ?? Self.defaultEngines()
    }

    // MARK: - The one decision

    /// The engine order for this device. The *only* place recognition asks
    /// what OS it is running on.
    private static func defaultEngines() -> [any HandwritingRecognizing] {
        var engines: [any HandwritingRecognizing] = []

        // ── Insertion point: platform stroke recognition ──────────────────
        // When PencilKit gains a stroke-based recogniser, add its engine
        // here, guarded by `if #available(iOS NN, *)`, and it becomes the
        // preferred engine on the OS versions that have it. Nothing else in
        // the app changes. As of the iOS 26.5 SDK there is no such API; see
        // the note at the top of this file.

        // Strokes beat pixels when a stroke engine is actually present. The
        // `#if` is compile-time on purpose: with no ML Kit in the project this
        // file must still build, and it does.
        #if canImport(MLKitDigitalInkRecognition)
        engines.append(DigitalInkHandwritingEngine())
        #endif

        // Always last, always available: no model to download, no dependency,
        // works offline on every supported OS.
        engines.append(VisionHandwritingEngine())
        return engines
    }

    // MARK: - Reading

    /// Reads handwriting, trying each engine in turn.
    ///
    /// Never throws and never returns nil. "Could not read this" is an empty
    /// result, which is a thing the notebook knows how to show.
    func recognize(
        drawing: PKDrawing,
        context: HandwritingRecognitionContext = HandwritingRecognitionContext()
    ) async -> HandwritingRecognitionResult {
        guard !drawing.strokes.isEmpty else { return .empty(engine: .none) }

        var attempted = false

        for (index, engine) in engines.enumerated() {
            if Task.isCancelled { return .empty(engine: .none) }
            guard await engine.isAvailable() else { continue }
            attempted = true

            do {
                let result = try await engine.recognize(drawing: drawing, context: context)
                guard !result.isEmpty else { continue }

                // Attribute honestly: an engine that only got its turn because
                // an earlier one had nothing is a fallback, whoever it is.
                let attributed = index == 0
                    ? result
                    : HandwritingRecognitionResult(
                        text: result.text,
                        confidence: result.confidence,
                        engine: index == 0 ? result.engine : .fallback,
                        recognizedAt: result.recognizedAt
                    )
                Log.debug(
                    Log.ocr,
                    "recognised by \(result.engine.rawValue) (\(result.text.count) chars)"
                )
                return attributed
            } catch is CancellationError {
                return .empty(engine: .none)
            } catch {
                // One engine failing is the next engine's turn, not an error
                // the reader should ever hear about. The category only.
                Log.error(Log.ocr, "engine \(engine.engine.rawValue) could not read a region")
                continue
            }
        }

        return .empty(engine: attempted ? .apple : .none)
    }

    /// Which engines this device actually has, for diagnostics and for the
    /// test suite. Not used to make decisions anywhere else.
    func availableEngines() async -> [RecognitionEngine] {
        var available: [RecognitionEngine] = []
        for engine in engines where await engine.isAvailable() {
            available.append(engine.engine)
        }
        return available
    }
}
