//
//  RecognitionCoordinator.swift
//  Memora
//
//  Runs recognition without ever getting in the way of writing.
//
//  Guarantees
//  ----------
//   * asynchronous     — never on the main thread
//   * debounced        — waits for a real pause, not for every pen lift
//   * cancellable      — a new stroke abandons in-flight work immediately
//   * non-blocking     — writing does not wait for a result, ever
//   * partial-tolerant — half a page of recognised text is still useful
//   * failure-tolerant — an unavailable recogniser is a no-op, not an error
//
//  Concurrency is capped so a burst of writing across several segments cannot
//  spawn unbounded Vision requests and compete with the ink render path for
//  GPU and memory.
//

import Foundation
import PencilKit

actor RecognitionCoordinator {

    /// The router. This coordinator owns *when* recognition happens; the
    /// service owns *which engine* does it. Nothing else in Memora talks to an
    /// engine directly.
    private let service: HandwritingRecognitionService

    /// At most this many recognition requests in flight at once.
    private let maxConcurrent = RecognitionTuning.maxConcurrentRecognitions

    init(service: HandwritingRecognitionService = HandwritingRecognitionService()) {
        self.service = service
    }
    private var inFlight = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Cheap memo so scrolling back over unchanged ink doesn't re-recognise it.
    private var cache: [CacheKey: HandwritingRecognitionResult] = [:]

    private struct CacheKey: Hashable {
        let drawingFingerprint: Int
        let rect: String
    }

    /// Recognises a region. Returns an empty result on any failure — the
    /// caller's job is to keep the notebook working, not to handle recogniser
    /// errors.
    func recognise(
        drawing: PKDrawing,
        rect: CGRect,
        context: HandwritingRecognitionContext = HandwritingRecognitionContext()
    ) async -> HandwritingRecognitionResult {
        // Bounds + stroke count are not a safe revision key: an edited stroke
        // can keep both values unchanged. Hash the encoded PencilKit drawing
        // so OCR is never reused for different ink that happens to occupy the
        // same rectangle. This runs on the recognition actor, never the pen/UI
        // path, and only after the debounce interval.
        let key = CacheKey(
            drawingFingerprint: drawing.dataRepresentation().hashValue,
            rect: "\(Int(rect.minX))-\(Int(rect.minY))-\(Int(rect.maxX))-\(Int(rect.maxY))"
        )
        if let cached = cache[key] { return cached }

        await acquireSlot()
        defer { releaseSlot() }

        guard !Task.isCancelled else { return .empty(engine: .none) }

        // The service never throws: every engine failure it sees becomes the
        // next engine's turn, and an exhausted chain is an empty result.
        var resolved = context
        if resolved.region == nil { resolved.region = rect }
        let result = await service.recognize(drawing: drawing, context: resolved)

        // Only a real reading is worth remembering. Caching "nothing" would
        // make a region that failed once — a model still downloading, a
        // cancelled pass — stay unread until the ink changed.
        if !result.isEmpty {
            cache[key] = result
            if cache.count > 256 { cache.removeAll(keepingCapacity: true) }
        }
        return result
    }

    func clearCache() {
        cache.removeAll()
    }

    // MARK: - Concurrency gate

    private func acquireSlot() async {
        if inFlight < maxConcurrent {
            inFlight += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
        inFlight += 1
    }

    private func releaseSlot() {
        inFlight = max(0, inFlight - 1)
        if !waiters.isEmpty, inFlight < maxConcurrent {
            let next = waiters.removeFirst()
            next.resume()
        }
    }
}
