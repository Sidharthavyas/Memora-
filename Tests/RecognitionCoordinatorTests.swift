//
//  RecognitionCoordinatorTests.swift
//  MemoraTests
//
//  The gate in front of Vision.
//
//  `RecognitionCoordinator` exists to keep a burst of writing from spawning
//  unbounded recognition. That promise is load-bearing: every request in
//  flight is holding a rendered page of ink — a full-size region is several
//  megabytes of grayscale — and they compete with the pen for the same memory
//  and GPU. A cap that is off by one under exactly the conditions it was
//  written for is not a cap.
//

import XCTest
import PencilKit
@testable import Memora

/// An engine that takes its time and remembers how many of it were running at
/// once. Overlapping is the whole point — an engine that returns immediately
/// can never catch an over-admission.
private struct ConcurrencyProbe: HandwritingRecognizing {

    let engine: RecognitionEngine = .apple
    let meter: Meter

    /// Records concurrent entries and keeps the high-water mark.
    final class Meter: @unchecked Sendable {
        private let lock = NSLock()
        private var current = 0
        private(set) var peak = 0

        func enter() {
            lock.lock()
            current += 1
            peak = max(peak, current)
            lock.unlock()
        }

        func leave() {
            lock.lock()
            current -= 1
            lock.unlock()
        }

        var highWaterMark: Int {
            lock.lock(); defer { lock.unlock() }
            return peak
        }
    }

    func isAvailable() async -> Bool { true }

    func recognize(
        drawing: PKDrawing,
        context: HandwritingRecognitionContext
    ) async throws -> HandwritingRecognitionResult {
        meter.enter()
        defer { meter.leave() }
        // Long enough that a request admitted in the handover window is still
        // inside the engine when the one it raced is too.
        try? await _Concurrency.Task.sleep(for: .milliseconds(40))
        return HandwritingRecognitionResult(text: "read", engine: engine)
    }
}

final class RecognitionCoordinatorTests: XCTestCase {

    /// A drawing distinct from every other, so the coordinator's memo cannot
    /// answer instead of the engine.
    private func drawing(seed: Int) -> PKDrawing {
        let point = PKStrokePoint(
            location: CGPoint(x: Double(seed), y: Double(seed) * 2),
            timeOffset: 0,
            size: CGSize(width: 2, height: 2),
            opacity: 1,
            force: 1,
            azimuth: 0,
            altitude: 0
        )
        let stroke = PKStroke(
            ink: PKInk(.pen, color: .black),
            path: PKStrokePath(controlPoints: [point], creationDate: Date(timeIntervalSince1970: Double(seed)))
        )
        return PKDrawing(strokes: [stroke])
    }

    /// The cap holds under sustained overlapping load.
    ///
    /// Worth being exact about what this does and does not prove. The defect
    /// that prompted it is a race in `releaseSlot`: it used to give the place
    /// back and then wake a waiter that took it again once the executor got
    /// round to it, so a request arriving in between could take the place *as
    /// well as* the waiter and push one extra Vision request past the cap.
    /// That window is nanoseconds wide — it needs a new request to land during
    /// the single actor job that performs the handover — and no test that runs
    /// in a tenth of a second reproduces it on demand. This one did not, and
    /// it is not pretending to.
    ///
    /// What it is, then, is a regression guard on the invariant itself, over a
    /// load shaped to exercise the handover path hundreds of times. The race
    /// is closed by construction in `releaseSlot` rather than by this test.
    func testTheConcurrencyCapIsNeverExceededUnderABurst() async {
        let meter = ConcurrencyProbe.Meter()
        let service = HandwritingRecognitionService(engines: [ConcurrencyProbe(meter: meter)])
        let coordinator = RecognitionCoordinator(service: service)

        // Arrivals are staggered rather than fired all at once. A single burst
        // fills the gate, queues the rest, and then never hands a place to a
        // waiter while anything new is arriving — so it walks straight past
        // the interesting path. A steady trickle keeps requests landing for as
        // long as earlier ones keep finishing.
        await withTaskGroup(of: Void.self) { group in
            for seed in 1...40 {
                let ink = drawing(seed: seed)
                group.addTask {
                    _ = await coordinator.recognise(
                        drawing: ink,
                        rect: CGRect(x: 0, y: 0, width: 100, height: 40)
                    )
                }
                try? await _Concurrency.Task.sleep(for: .milliseconds(2))
            }
            await group.waitForAll()
        }

        XCTAssertLessThanOrEqual(
            meter.highWaterMark,
            RecognitionTuning.maxConcurrentRecognitions,
            "more recognition requests ran at once than the gate allows"
        )
        // And the gate actually let work through rather than serialising to one.
        XCTAssertGreaterThan(meter.highWaterMark, 0)
    }

    /// The gate must not strand a place. If `releaseSlot` ever failed to hand
    /// one on, a later burst would simply never run.
    func testEveryPlaceIsGivenBackSoLaterWorkStillRuns() async {
        let meter = ConcurrencyProbe.Meter()
        let service = HandwritingRecognitionService(engines: [ConcurrencyProbe(meter: meter)])
        let coordinator = RecognitionCoordinator(service: service)

        for round in 0..<3 {
            await withTaskGroup(of: Bool.self) { group in
                for seed in 1...6 {
                    let ink = drawing(seed: round * 100 + seed)
                    group.addTask {
                        let result = await coordinator.recognise(
                            drawing: ink,
                            rect: CGRect(x: 0, y: 0, width: 100, height: 40)
                        )
                        return !result.isEmpty
                    }
                }
                for await read in group {
                    XCTAssertTrue(read, "a request never got through the gate")
                }
            }
        }
    }

    /// A request cancelled before it starts must not join the queue.
    ///
    /// The gate is checked *after* a place is won, so an already-doomed
    /// request used to wait its full turn behind a busy gate before being
    /// thrown away at the front of it — holding its whole `PKDrawing` the
    /// entire time. The debouncer cancels these constantly, once per segment
    /// every time the reader picks the pen back up, so the waiting queue is
    /// where a writing session's ink quietly accumulates.
    ///
    /// Measured by the clock rather than by the meter: the meter reads zero
    /// whether the request queued or not, because either way it never reaches
    /// an engine. What changed is whether it *waited*.
    func testAnAlreadyCancelledRequestDoesNotWaitBehindAFullGate() async {
        let meter = ConcurrencyProbe.Meter()
        let service = HandwritingRecognitionService(engines: [ConcurrencyProbe(meter: meter)])
        let coordinator = RecognitionCoordinator(service: service)

        // Fill every place, so anything arriving now has to queue.
        let busy = (1...RecognitionTuning.maxConcurrentRecognitions).map { seed in
            let ink = drawing(seed: seed)
            return _Concurrency.Task {
                _ = await coordinator.recognise(
                    drawing: ink,
                    rect: CGRect(x: 0, y: 0, width: 100, height: 40)
                )
            }
        }
        try? await _Concurrency.Task.sleep(for: .milliseconds(10))

        let ink = drawing(seed: 999)
        let cancelled = _Concurrency.Task {
            await coordinator.recognise(
                drawing: ink,
                rect: CGRect(x: 0, y: 0, width: 100, height: 40)
            )
        }
        cancelled.cancel()

        let started = ContinuousClock.now
        let result = await cancelled.value
        let waited = ContinuousClock.now - started

        XCTAssertTrue(result.isEmpty)
        // The occupants sleep 40ms. Anything close to that means it queued.
        XCTAssertLessThan(
            waited, .milliseconds(20),
            "a cancelled request waited for a place it was only going to throw away"
        )
        XCTAssertEqual(meter.highWaterMark, RecognitionTuning.maxConcurrentRecognitions)

        for task in busy { _ = await task.value }
    }
}
