//
//  HandwritingRecognition.swift
//  Memora
//
//  The vocabulary of handwriting recognition: one normalised result, one
//  context, one protocol. Nothing provider-specific crosses this boundary.
//
//  Why this exists
//  ---------------
//  Recognition is the part of Memora most likely to be replaced. Vision reads
//  rendered ink today; a stroke-based engine may read the strokes themselves
//  tomorrow, on some OS versions and not others. Everything downstream — the
//  notebook, the extractor, search, the Daily Summary — wants one thing from
//  all of that: text it can trust, and a note of where the text came from.
//
//  So the engines are interchangeable and the rest of the app never names one.
//  `HandwritingRecognitionService` is the only type that knows which engine
//  ran, and the only place the decision is made.
//
//  Naming note: the protocol is `HandwritingRecognizing` rather than
//  `HandwritingRecognizer`, because `HandwritingRecognizer` is already the
//  concrete Vision actor this project has shipped with. Renaming a working
//  type to free up a name would be a larger change than this feature needs.
//

import Foundation
import CoreGraphics
import PencilKit

/// Which engine produced a reading. Recorded so a wrong reading can be
/// attributed, and so a device that silently fell back can be spotted.
enum RecognitionEngine: String, Sendable, Codable, Equatable {
    /// Apple's on-device recognition. Today that is Vision's text recogniser
    /// reading rendered ink; if PencilKit ever exposes stroke recognition it
    /// takes this same case, because to the rest of the app it is the same
    /// promise — Apple's recogniser, on this device, offline.
    case apple

    /// Google ML Kit Digital Ink, reading strokes rather than pixels.
    case googleDigitalInk

    /// A previously-tried engine's result was unusable and a later engine in
    /// the chain answered instead.
    case fallback

    /// No engine was able to run. Distinct from "ran and found nothing".
    case none
}

/// What an engine is told about the writing it is being asked to read.
///
/// Every field is a hint. An engine that cannot use one ignores it; nothing
/// here is required for a reading to happen.
struct HandwritingRecognitionContext: Sendable, Equatable {

    /// The region of the page to read, in notebook units. `nil` means the
    /// whole drawing — which is almost never what the notebook wants, because
    /// a page is many notes.
    var region: CGRect?

    /// Text already recognised in or near this region, for engines that
    /// accept a prior. Not used by Vision, which has no such parameter.
    var previousText: String?

    /// BCP-47 language tags, most preferred first. Engines filter this against
    /// what they actually support rather than failing on an unsupported tag.
    var languages: [String]

    /// Which page the writing sits on. Carried for engines and for logging;
    /// never used to guess at content.
    var pageIndex: Int?

    /// Words the reader actually uses that no dictionary knows — names,
    /// products, jargon — taken from their own notebook. With language
    /// correction on, Vision corrects *towards* these instead of turning
    /// "Nidhi" into the nearest English word.
    var vocabulary: [String]

    init(
        region: CGRect? = nil,
        previousText: String? = nil,
        languages: [String] = HandwritingRecognitionContext.defaultLanguages,
        pageIndex: Int? = nil,
        vocabulary: [String] = []
    ) {
        self.region = region
        self.previousText = previousText
        self.languages = languages
        self.pageIndex = pageIndex
        self.vocabulary = vocabulary
    }

    /// English first, then whatever the reader's device is set to. The list is
    /// a preference order, not a promise: each engine keeps the tags it knows.
    static var defaultLanguages: [String] {
        var tags = ["en-US"]
        for language in Locale.preferredLanguages.prefix(3) where !tags.contains(language) {
            tags.append(language)
        }
        return tags
    }
}

/// One reading of some handwriting, in the only shape the rest of the app sees.
struct HandwritingRecognitionResult: Sendable, Equatable {

    let text: String

    /// 0…1 where an engine reports one meaningfully. Deliberately optional:
    /// Vision reports confidence in coarse buckets and is perfectly capable of
    /// being certain and wrong, so this project does not pretend that number
    /// means more than it does.
    let confidence: Double?

    let engine: RecognitionEngine
    let recognizedAt: Date

    init(
        text: String,
        confidence: Double? = nil,
        engine: RecognitionEngine,
        recognizedAt: Date = .now
    ) {
        self.text = text
        self.confidence = confidence
        self.engine = engine
        self.recognizedAt = recognizedAt
    }

    /// Nothing legible. Not an error: the reader may have drawn a diagram.
    static func empty(engine: RecognitionEngine) -> HandwritingRecognitionResult {
        HandwritingRecognitionResult(text: "", confidence: nil, engine: engine)
    }

    var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Timing for the recognition path. One place, so "recognise less often"
/// is a one-line change rather than a hunt through the notebook.
enum RecognitionTuning {

    /// How long the pen has to be still before a region is read.
    ///
    /// Long enough that the many pen-lifts inside one word do not each start a
    /// recognition pass, short enough that text appears while the thought is
    /// still fresh. Recognition is also cancelled outright when writing
    /// resumes in the same region, so this is a floor on latency, not on work.
    static let debounceInterval: TimeInterval = 0.8

    /// Vision requests allowed to be in flight at once across the notebook.
    static let maxConcurrentRecognitions = 2

    /// How long the pen must stay still before Memora offers "Add as task"
    /// for writing it found nothing in. Reading still happens after
    /// `debounceInterval`; only the *offer* waits, so it stops jumping from
    /// paragraph to paragraph while the reader is still writing.
    static let actionableOfferDelay: TimeInterval = 4
}

/// An engine that can read handwriting.
///
/// Implementations are expected to be cheap to hold and safe to keep for the
/// life of the app: the service creates each one once, because initialising a
/// recogniser per stroke is the kind of thing that makes a notebook stutter.
protocol HandwritingRecognizing: Sendable {

    /// Which engine this is, for the result and for logging.
    var engine: RecognitionEngine { get }

    /// Whether this engine can run right now, on this OS, on this device, with
    /// whatever models it needs already in place. Asked before every use, so
    /// an engine whose model is still downloading can simply say "not yet".
    func isAvailable() async -> Bool

    /// Reads the writing. Throwing is allowed; the service turns any failure
    /// into the next engine's turn, and never lets one reach the notebook.
    func recognize(
        drawing: PKDrawing,
        context: HandwritingRecognitionContext
    ) async throws -> HandwritingRecognitionResult
}
