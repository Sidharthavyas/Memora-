//
//  HandwritingRecognitionServiceTests.swift
//  MemoraTests
//
//  The router, tested against stub engines, plus the one real engine this
//  device actually has.
//
//  The point of these is the contract the rest of Memora relies on: the
//  service never throws, never returns nil, tries engines in order, and a
//  broken engine is the next engine's turn rather than a broken notebook.
//

import XCTest
import PencilKit
@testable import Memora

/// An engine whose behaviour the test decides.
private struct StubEngine: HandwritingRecognizing {

    enum Behaviour {
        case text(String)
        case empty
        case failure
        case unavailable
        case hang
    }

    let engine: RecognitionEngine
    let behaviour: Behaviour
    let calls: Calls

    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int {
            lock.lock(); defer { lock.unlock() }
            return value
        }
        func record() {
            lock.lock(); value += 1; lock.unlock()
        }
    }

    struct Failure: Error {}

    func isAvailable() async -> Bool {
        if case .unavailable = behaviour { return false }
        return true
    }

    func recognize(
        drawing: PKDrawing,
        context: HandwritingRecognitionContext
    ) async throws -> HandwritingRecognitionResult {
        calls.record()
        switch behaviour {
        case .text(let value):
            return HandwritingRecognitionResult(text: value, engine: engine)
        case .empty:
            return .empty(engine: engine)
        case .failure:
            throw Failure()
        case .unavailable:
            return .empty(engine: engine)
        case .hang:
            try await Task.sleep(for: .seconds(30))
            return .empty(engine: engine)
        }
    }
}

final class HandwritingRecognitionServiceTests: XCTestCase {

    /// Any non-empty drawing; the stubs never look at it.
    private func someDrawing() -> PKDrawing {
        PersistenceTests.makeDrawing(strokeCount: 2)
    }

    private func stub(
        _ engine: RecognitionEngine,
        _ behaviour: StubEngine.Behaviour
    ) -> (StubEngine, StubEngine.Calls) {
        let calls = StubEngine.Calls()
        return (StubEngine(engine: engine, behaviour: behaviour, calls: calls), calls)
    }

    func testTheFirstUsableEngineWins() async {
        let (first, firstCalls) = stub(.googleDigitalInk, .text("from strokes"))
        let (second, secondCalls) = stub(.apple, .text("from pixels"))
        let service = HandwritingRecognitionService(engines: [first, second])

        let result = await service.recognize(drawing: someDrawing())

        XCTAssertEqual(result.text, "from strokes")
        XCTAssertEqual(result.engine, .googleDigitalInk)
        XCTAssertEqual(firstCalls.count, 1)
        // The second engine is never even asked. That is the whole cost model.
        XCTAssertEqual(secondCalls.count, 0)
    }

    func testAnEngineThatThrowsIsTheNextEnginesTurn() async {
        let (broken, brokenCalls) = stub(.googleDigitalInk, .failure)
        let (working, workingCalls) = stub(.apple, .text("read anyway"))
        let service = HandwritingRecognitionService(engines: [broken, working])

        let result = await service.recognize(drawing: someDrawing())

        XCTAssertEqual(result.text, "read anyway")
        // Attributed as a fallback, because that is what happened.
        XCTAssertEqual(result.engine, .fallback)
        XCTAssertEqual(brokenCalls.count, 1)
        XCTAssertEqual(workingCalls.count, 1)
    }

    func testAnEngineThatReadsNothingIsAlsoTheNextEnginesTurn() async {
        let (silent, _) = stub(.googleDigitalInk, .empty)
        let (working, _) = stub(.apple, .text("read anyway"))
        let service = HandwritingRecognitionService(engines: [silent, working])

        let result = await service.recognize(drawing: someDrawing())
        XCTAssertEqual(result.text, "read anyway")
    }

    func testAnUnavailableEngineIsNeverCalled() async {
        let (missing, missingCalls) = stub(.googleDigitalInk, .unavailable)
        let (working, _) = stub(.apple, .text("read anyway"))
        let service = HandwritingRecognitionService(engines: [missing, working])

        let result = await service.recognize(drawing: someDrawing())

        XCTAssertEqual(result.text, "read anyway")
        XCTAssertEqual(missingCalls.count, 0, "an unavailable engine was asked to read")
        let available = await service.availableEngines()
        XCTAssertEqual(available, [.apple])
    }

    func testEveryEngineFailingIsAnEmptyResultAndNotAnError() async {
        let (a, _) = stub(.googleDigitalInk, .failure)
        let (b, _) = stub(.apple, .failure)
        let service = HandwritingRecognitionService(engines: [a, b])

        let result = await service.recognize(drawing: someDrawing())

        XCTAssertTrue(result.isEmpty)
        XCTAssertEqual(result.text, "")
    }

    func testAnEmptyDrawingAsksNobody() async {
        let (engine, calls) = stub(.apple, .text("should not happen"))
        let service = HandwritingRecognitionService(engines: [engine])

        let result = await service.recognize(drawing: PKDrawing())

        XCTAssertTrue(result.isEmpty)
        XCTAssertEqual(result.engine, .none)
        XCTAssertEqual(calls.count, 0)
    }

    func testCancellationStopsRecognitionWithoutThrowing() async {
        let (slow, _) = stub(.apple, .hang)
        let service = HandwritingRecognitionService(engines: [slow])

        let task = Task { await service.recognize(drawing: someDrawing()) }
        task.cancel()
        let result = await task.value

        // Cancelled work produces an empty result, never a thrown error and
        // never a crash on the notebook's path.
        XCTAssertTrue(result.isEmpty)
    }

    func testTheRegionIsPassedThroughToTheEngine() async {
        actor Captured {
            var context: HandwritingRecognitionContext?
            func store(_ value: HandwritingRecognitionContext) { context = value }
        }
        let captured = Captured()

        struct Capturing: HandwritingRecognizing {
            let engine: RecognitionEngine = .apple
            let captured: Captured
            func isAvailable() async -> Bool { true }
            func recognize(
                drawing: PKDrawing,
                context: HandwritingRecognitionContext
            ) async throws -> HandwritingRecognitionResult {
                await captured.store(context)
                return HandwritingRecognitionResult(text: "ok", engine: engine)
            }
        }

        let service = HandwritingRecognitionService(engines: [Capturing(captured: captured)])
        let region = CGRect(x: 10, y: 20, width: 300, height: 90)
        _ = await service.recognize(
            drawing: someDrawing(),
            context: HandwritingRecognitionContext(region: region, pageIndex: 7)
        )

        let context = await captured.context
        XCTAssertEqual(context?.region, region)
        XCTAssertEqual(context?.pageIndex, 7)
        XCTAssertEqual(context?.languages.first, "en-US")
    }

    // MARK: - The real engine on this device

    func testThisDeviceAlwaysHasAtLeastOneEngine() async {
        let service = HandwritingRecognitionService()
        let available = await service.availableEngines()
        // Vision needs no dependency and no model download, so a device with
        // nothing else must still be able to read handwriting.
        XCTAssertTrue(available.contains(.apple), "no recognition engine is available at all")
    }

    func testRealHandwritingGoesThroughTheServiceEndToEnd() async {
        var synth = HandwritingSynthesizer(seed: 0x5EED_1234)
        let (strokes, _) = synth.write(
            "milk and eggs",
            origin: CGPoint(x: 130, y: 200),
            width: 760
        )
        let drawing = PKDrawing(strokes: strokes)
        let region = NoteSegmentationService().regions(in: drawing).first?.bounds ?? drawing.bounds

        let service = HandwritingRecognitionService()
        let result = await service.recognize(
            drawing: drawing,
            context: HandwritingRecognitionContext(region: region)
        )

        XCTAssertFalse(result.isEmpty, "the service read nothing from legible handwriting")
        XCTAssertTrue(
            result.engine == .apple || result.engine == .googleDigitalInk || result.engine == .fallback,
            "unexpected engine \(result.engine)"
        )
    }

    func testMultipleLinesComeBackAsMultipleLines() async {
        var synth = HandwritingSynthesizer(seed: 0x5EED_1234)
        let (strokes, _) = synth.write(
            "meeting at 5pm\nmilk and eggs",
            origin: CGPoint(x: 130, y: 200),
            width: 760
        )
        let drawing = PKDrawing(strokes: strokes)

        let service = HandwritingRecognitionService()
        let result = await service.recognize(
            drawing: drawing,
            context: HandwritingRecognitionContext(region: drawing.bounds)
        )

        XCTAssertFalse(result.isEmpty)
        // Two written lines come back as two, not as one run-on line. This is
        // the part of the round trip a test can honestly assert.
        XCTAssertTrue(result.text.contains("\n"), "line breaks were lost: \(result.text)")
        XCTAssertEqual(result.text.split(separator: "\n").count, 2)

        // Digit fidelity is deliberately *not* asserted here. The synthesiser's
        // glyph table draws a "5" that Vision reads as "s" — which says
        // something about the test's handwriting, not about the pipeline, and
        // asserting it would make this test a synthesiser test.
    }
}
