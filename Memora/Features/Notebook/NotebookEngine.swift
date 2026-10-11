//
//  NotebookEngine.swift
//  Memora
//
//  The infinite notebook's brain.
//
//  Responsibilities
//  ----------------
//   * owns the in-memory segment list and each segment's live PKDrawing
//   * extends the document when the user approaches the end
//   * resolves and records NotebookLocations
//   * autosaves ink without ever blocking the pen
//   * hands recognised regions to the OCR and intelligence pipelines
//
//  What it deliberately does not do
//  --------------------------------
//  It does not own a giant canvas. There is no 10,000,000-unit paper and no
//  Int.max content height. The notebook is a list of fixed-height segments
//  that grows by two at a time, forever. The user experiences one continuous
//  page; the storage layer sees an append-only list.
//

import Foundation
import SwiftUI
import PencilKit
import SwiftData
import Observation

@MainActor
@Observable
final class NotebookEngine {

    // MARK: - In-memory segment

    /// A segment as the running notebook sees it.
    /// The `PKDrawing` here is the live, authoritative ink for the session;
    /// `isDirty` marks it as owing a write to the store.
    final class LiveSegment: Identifiable {
        let id: UUID
        var index: Int
        var drawing: PKDrawing
        var typedText: String
        var typedTextStyle: TypedTextStyle
        var isDirty: Bool = false
        var isLoaded: Bool
        /// The day this page is filed under, or `nil` while it is still blank
        /// runway. Set by the first stroke and never moved afterwards.
        var dayStart: Date?

        /// Whether anything has ever been put on this page.
        var hasContent: Bool {
            !drawing.strokes.isEmpty || !typedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        init(
            id: UUID,
            index: Int,
            drawing: PKDrawing = PKDrawing(),
            typedText: String = "",
            typedTextStyle: TypedTextStyle = .default,
            isLoaded: Bool = false,
            dayStart: Date? = nil
        ) {
            self.id = id
            self.index = index
            self.drawing = drawing
            self.typedText = typedText
            self.typedTextStyle = typedTextStyle
            self.isLoaded = isLoaded
            self.dayStart = dayStart
        }
    }

    // MARK: - Observable state

    /// Segments in document order.
    private(set) var segments: [LiveSegment] = []

    /// Current content height in notebook units. Grows, never shrinks.
    var contentHeight: CGFloat {
        NotebookGeometry.contentHeight(segmentCount: max(segments.count, 1))
    }

    /// Visible window, in global notebook units. Written by the scroll host.
    private(set) var visibleRange: ClosedRange<CGFloat> = 0...1

    /// Fraction of the document currently scrolled, 0…1. Drives the scrollbar.
    private(set) var scrollProgress: Double = 0

    /// Height of the viewport in notebook units. Drives scrollbar thumb size.
    private(set) var viewportHeight: CGFloat = 1

    /// Set when something wants the notebook to move to a specific place.
    /// The scroll host observes this, performs the scroll, then clears it.
    var pendingJump: NotebookJump?

    /// Set while a note is being visually focused after a jump.
    var focusedNoteRange: ClosedRange<CGFloat>?

    /// True while ink is being laid down. Used to hide chrome.
    private(set) var isWriting = false

    /// Margin detections currently on the page, keyed by global Y.
    private(set) var markers: [MarginMarker] = []

    /// Which page the reader is on, and what the page rail should say about
    /// it. Recomputed whenever the viewport or the page list moves.
    private(set) var pageContext = NotebookPageContext()

    // MARK: - Dependencies

    private let documentID: UUID
    private let store: NotebookStore
    private let recognition: RecognitionCoordinator
    private let intelligence: AIAnalysisCoordinator
    private let segmentation: NoteSegmentationService
    private let settings: AppSettings
    private let notificationService: NotificationService?

    /// Autosave runs on a pause in writing, and unconditionally on lifecycle
    /// changes. Serialising a large PKDrawing is expensive, so it is debounced
    /// and performed off the main actor.
    private let autosaveDebouncer = Debouncer(seconds: 0.9)

    /// A persistent-store failure should not hammer the disk every 900 ms.
    /// New edits still use the normal autosave cadence, while a failed save
    /// gets a slower independent retry even if the user stops writing.
    private let saveFailureRetryDebouncer = Debouncer(seconds: 5.0)

    /// Recognition waits out a longer pause: the pen lifts many times inside
    /// one sentence, and recognising a half-written word is worse than waiting.
    private let recognitionDebouncer = KeyedDebouncer(seconds: RecognitionTuning.debounceInterval)
    /// Holds back the "Add as task" offer until writing has settled.
    private let offerDebouncer = KeyedDebouncer(seconds: RecognitionTuning.actionableOfferDelay)

    /// Segments touched since the last save.
    private var dirtySegmentIDs: Set<UUID> = []

    init(
        documentID: UUID,
        store: NotebookStore,
        recognition: RecognitionCoordinator,
        intelligence: AIAnalysisCoordinator,
        segmentation: NoteSegmentationService,
        settings: AppSettings,
        notificationService: NotificationService? = nil
    ) {
        self.documentID = documentID
        self.store = store
        self.recognition = recognition
        self.intelligence = intelligence
        self.segmentation = segmentation
        self.settings = settings
        self.notificationService = notificationService
    }

    // MARK: - Lifecycle

    /// Loads the segment skeleton. Ink itself is loaded lazily, per segment,
    /// as the segment enters the live window — so opening the notebook is
    /// O(segments) metadata, not O(total ink).
    func open() async {
        // Pages written before dates existed get one, once, from the only
        // evidence the store kept. See `backfillSegmentDays`.
        await store.backfillSegmentDays(documentID: documentID)

        let descriptors = await store.loadSegmentDescriptors(documentID: documentID)
        if descriptors.isEmpty {
            // A brand new notebook: lay down the initial runway.
            let created = await store.createSegments(
                documentID: documentID,
                startingAt: 0,
                count: NotebookGeometry.initialSegmentCount
            )
            segments = created.map { LiveSegment(id: $0.id, index: $0.index, isLoaded: true) }
        } else {
            segments = descriptors
                .sorted { $0.index < $1.index }
                .map {
                    LiveSegment(
                        id: $0.id,
                        index: $0.index,
                        typedText: $0.typedText,
                        typedTextStyle: $0.typedTextStyle,
                        // A segment with nothing stored has nothing to wait
                        // for. This used to start every page — including the
                        // blank ones — as "not loaded", and the host locks the
                        // canvas until a page loads, so the pen did nothing on
                        // a fresh page until a disk read for data that was
                        // never there came back. Blank pages are exactly where
                        // new writing goes, so that was the dead spot the
                        // reader hit most.
                        isLoaded: !$0.hasContent,
                        dayStart: $0.dayStart
                    )
                }
        }
        Log.info(Log.notebook, "notebook opened with \(segments.count) pages")
        await ensureTrailingRunway()
        refreshPageContext()

        // Notes written before this build could read a line as it was written
        // are caught up in the background. Opening the notebook never waits
        // for it, and it never runs twice for the same text.
        Task { [weak self] in await self?.catchUpLocalExtraction() }
    }

    /// Reads any note whose current text this version of the extractor has
    /// not seen yet.
    ///
    /// Runs in batches until the notebook is caught up, rather than once over
    /// the most recent few hundred notes. A fix to the reader has to reach
    /// the whole notebook — a long notebook where only the recent end was
    /// re-read is a notebook where the same sentence is read two different
    /// ways depending on how far back it was written. The loop is bounded so
    /// a note that somehow refuses to settle cannot spin here forever.
    private func catchUpLocalExtraction() async {
        guard settings.recogniseHandwriting else { return }

        var passes = 0
        while passes < 40 {
            guard !Task.isCancelled else { return }
            let pending = await store.notesAwaitingLocalExtraction(documentID: documentID)
            guard !pending.isEmpty else { break }
            passes += 1
            Log.debug(Log.notebook, "reading \(pending.count) note(s) not yet extracted")
            for note in pending {
                guard !Task.isCancelled else { return }
                await extractItems(from: note.recognisedText, noteID: note.id)
            }
            // Let the pen through between batches. Catching up is never
            // urgent, and it must never be what the writing waits behind.
            await Task.yield()
        }

        await refreshMarkers()
    }

    /// Loads one segment's ink. Decoding happens off the main actor.
    func loadInk(for segmentID: UUID) async {
        guard let segment = segments.first(where: { $0.id == segmentID }), !segment.isLoaded else { return }
        let data = await store.loadDrawingData(segmentID: segmentID)
        let drawing = await Task.detached(priority: .userInitiated) {
            DrawingCodec.decode(data)
        }.value

        // Recheck after suspension: another load may have won the race.
        //
        // This deliberately does *not* bail on `isDirty`. A segment can be
        // dirty without its drawing having changed — typing marks it, and the
        // keyboard layer is live while the canvas is still locked — and
        // refusing to finish here left `isLoaded` false forever. The host
        // gates Pencil input on that flag, so the page stayed silently deaf to
        // the pen for the rest of the session with nothing on screen to say
        // why. The drawing itself cannot have changed while unloaded, because
        // that is precisely when the canvas will not accept a stroke.
        guard !segment.isLoaded else { return }
        segment.drawing = drawing
        segment.isLoaded = true
        relocateOverflowInk(from: segment)
    }

    /// Moves ink that was stored below a page's own bottom edge onto the page
    /// it visually belongs to.
    ///
    /// Before the gutter existed the paper ran continuously across the seam
    /// between two canvases, and a stroke dragged past the bottom of one page
    /// stayed in that page's drawing at a Y greater than the page is tall. It
    /// rendered anyway, because the canvas did not clip, so nobody could tell.
    /// Now the canvas clips to its own sheet — which is what makes the page
    /// edge honest — and that ink would simply vanish.
    ///
    /// So it is carried across, once, the first time the page is read off
    /// disk. Only strokes lying *entirely* past the edge move: one that
    /// straddles it is a letter the reader drew across the old seam, and
    /// moving it whole would push its top half off the top of the next page
    /// instead. Those keep their place and lose a few units of tail at the
    /// paper's edge.
    ///
    /// A drag cannot cover a whole page's height — the notebook does not
    /// scroll while the pen is down — so one page of travel is all this ever
    /// has to handle.
    private func relocateOverflowInk(from segment: LiveSegment) {
        let edge = NotebookGeometry.segmentHeight
        let overflow = segment.drawing.strokes.filter { $0.renderBounds.minY >= edge }
        guard !overflow.isEmpty else { return }

        guard let next = segments.first(where: { $0.index == segment.index + 1 }), next.isLoaded else {
            // The page below has not been read yet. Leave everything exactly
            // where it is and try again when it has: a half-finished move
            // would be worse than a late one.
            return
        }

        let kept = segment.drawing.strokes.filter { $0.renderBounds.minY < edge }
        let moved = overflow.map { stroke -> PKStroke in
            var copy = stroke
            copy.transform = copy.transform.concatenating(
                CGAffineTransform(translationX: 0, y: -NotebookGeometry.segmentHeight)
            )
            return copy
        }

        segment.drawing = PKDrawing(strokes: kept)
        segment.isDirty = true
        dirtySegmentIDs.insert(segment.id)

        next.drawing = PKDrawing(strokes: next.drawing.strokes + moved)
        next.isDirty = true
        dirtySegmentIDs.insert(next.id)
        // The ink is the source page's writing, so the page it lands on is
        // part of the same day's entry — not of today, which may be months
        // later than the afternoon this was written.
        file(next, under: segment.dayStart ?? DailySummary.startOfDay(for: .now))

        Log.info(
            Log.notebook,
            "moved \(moved.count) stroke(s) from page \(segment.index) onto page \(next.index)"
        )
        scheduleAutosave()
        scheduleRecognition(for: segment.id)
        scheduleRecognition(for: next.id)
    }

    /// Flushes everything. Called on scene phase changes and on close.
    func flush() async {
        await autosaveDebouncer.cancel()
        await saveFailureRetryDebouncer.cancel()
        await persistDirtySegments()
    }

    /// Applies the master handwriting/intelligence preference immediately.
    /// Turning it off cancels pending OCR and network analysis and removes
    /// contextual glyphs. Turning it back on rechecks the currently visible
    /// loaded segments without scanning an arbitrarily long notebook.
    func recognitionPreferenceChanged(isEnabled: Bool) async {
        if !isEnabled {
            await recognitionDebouncer.cancelAll()
            await intelligence.suspend()
            markers.removeAll()
            return
        }

        let first = NotebookGeometry.split(globalY: visibleRange.lowerBound).index
        let last = NotebookGeometry.split(globalY: max(visibleRange.lowerBound, visibleRange.upperBound - 0.5)).index
        for segment in segments where segment.index >= first && segment.index <= last && segment.isLoaded {
            scheduleRecognition(for: segment.id)
        }
    }

    // MARK: - Segment order + location resolution

    var segmentOrder: [UUID] { segments.map(\.id) }

    func segment(withID id: UUID) -> LiveSegment? {
        segments.first { $0.id == id }
    }

    func globalY(for location: NotebookLocation) -> CGFloat? {
        location.resolveGlobalY(segmentOrder: segmentOrder)
    }

    func location(forGlobalY y: CGFloat, height: CGFloat = 0) -> NotebookLocation? {
        NotebookLocation.fromGlobalY(
            y,
            documentID: documentID,
            segmentOrder: segmentOrder,
            height: height
        )
    }

    // MARK: - Extension
    //
    // The one rule that makes infinity feel seamless: segments are only ever
    // *appended*. Existing segments never move and never change height, so
    // extending the notebook cannot move the content under the user's pen,
    // cannot change the scroll offset, and cannot make the scrollbar jump.

    /// Called by the scroll host as the viewport moves.
    func viewportDidChange(visible: ClosedRange<CGFloat>, viewportHeight: CGFloat) {
        self.visibleRange = visible
        self.viewportHeight = max(1, viewportHeight)

        let maxScroll = max(0, contentHeight - viewportHeight)
        scrollProgress = maxScroll > 0 ? min(1, max(0, Double(visible.lowerBound / maxScroll))) : 0

        refreshPageContext()
        Task { await ensureTrailingRunway() }
    }

    // MARK: - Pages
    //
    // The rail above the toolbar is the only page control there is, so
    // everything it needs is derived here rather than in the view: which page
    // the reader is on, which day it belongs to, how many pages that day has,
    // and whether there is anywhere to turn in either direction.

    /// The page occupying the most of the viewport.
    ///
    /// Not the page under the top edge: when the reader parks a gutter near
    /// the top of the screen, the page above it fills a sliver and the page
    /// below fills the screen, and naming the sliver would make the rail
    /// disagree with what the reader is plainly looking at.
    var currentPageIndex: Int {
        let top = visibleRange.lowerBound
        let bottom = visibleRange.upperBound
        let first = NotebookGeometry.split(globalY: top).index
        let last = NotebookGeometry.split(globalY: max(top, bottom - 0.5)).index
        guard last > first else { return clampPage(first) }

        var best = first
        var bestOverlap: CGFloat = -1
        for index in first...last {
            let pageTop = NotebookGeometry.segmentTop(index: index)
            let pageBottom = pageTop + NotebookGeometry.segmentHeight
            let overlap = min(bottom, pageBottom) - max(top, pageTop)
            if overlap > bestOverlap {
                bestOverlap = overlap
                best = index
            }
        }
        return clampPage(best)
    }

    private func clampPage(_ index: Int) -> Int {
        min(max(0, index), max(0, segments.count - 1))
    }

    /// Recomputes what the page rail shows. Cheap, and idempotent — it assigns
    /// only when something actually changed, so it can be called from the
    /// scroll path without making SwiftUI re-render on every frame.
    func refreshPageContext() {
        let index = currentPageIndex
        guard let page = segments.first(where: { $0.index == index }) else { return }

        // An undated page is blank runway, and the only thing anyone can do
        // with it is write on it now — which would file it under today. So the
        // rail says today, and it will still say today once the pen lands.
        let today = DailySummary.startOfDay(for: .now)
        let day = page.dayStart ?? today

        let sameDay = segments
            .filter { ($0.dayStart ?? today) == day && ($0.dayStart != nil || $0.index == index) }
            .sorted { $0.index < $1.index }
        let positionInDay = (sameDay.firstIndex { $0.index == index } ?? 0) + 1

        // The last page with anything on it. Everything past it is runway, and
        // turning forward from there is "a new page" rather than "the next
        // page" — which is the difference between the › and the + in the rail.
        let lastWritten = segments.filter(\.hasContent).map(\.index).max()
        let hasNextWritten = (lastWritten ?? -1) > index

        let context = NotebookPageContext(
            pageIndex: index,
            pageCount: segments.count,
            day: day,
            isDated: page.dayStart != nil,
            pageInDay: positionInDay,
            pagesInDay: max(sameDay.count, positionInDay),
            hasPrevious: index > 0,
            hasNextWrittenPage: hasNextWritten
        )
        if context != pageContext { pageContext = context }
    }

    /// Turns to a page by index, framing its top edge.
    func goToPage(_ index: Int, animated: Bool = true) {
        let target = clampPage(index)
        pendingJump = NotebookJump(
            globalY: NotebookGeometry.segmentTop(index: target),
            height: 0,
            animated: animated,
            shouldFocus: false,
            isScrub: true
        )
    }

    func goToPreviousPage() {
        goToPage(currentPageIndex - 1)
    }

    /// Turns forward. If there is no page ahead yet the notebook grows one
    /// first, so the control is never dead and the reader never has to think
    /// about where the paper comes from.
    func goToNextPage() {
        let target = currentPageIndex + 1
        guard target >= segments.count else {
            goToPage(target)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            if target >= self.segments.count { _ = await self.extendNotebook() }
            // Ask whether the page exists now, rather than whether *this* call
            // is the one that made it. Scrolling to the end of the notebook
            // already asks for runway, so the reader reaching the last page
            // and then tapping + is two requests for the same two pages: the
            // second finds them already there, appends nothing, and used to
            // conclude it had nowhere to go. The control did nothing, exactly
            // when it was most obviously the thing to press.
            guard target < self.segments.count else { return }
            self.goToPage(target)
        }
    }

    /// Guarantees at least one full segment of blank paper below the deepest
    /// point the user can currently see or write at.
    func ensureTrailingRunway() async {
        let needUpTo = visibleRange.upperBound + NotebookGeometry.extensionTriggerDistance
        guard needUpTo > contentHeight else { return }
        await extendNotebook()
    }

    /// Appends a batch of segments. Preserves every existing drawing, every
    /// note anchor and the current scroll position by construction.
    @discardableResult
    func extendNotebook() async -> Int {
        let startIndex = (segments.map(\.index).max() ?? -1) + 1
        let created = await store.createSegments(
            documentID: documentID,
            startingAt: startIndex,
            count: NotebookGeometry.extensionBatchSize
        )
        guard !created.isEmpty else { return 0 }
        let new = created.map { LiveSegment(id: $0.id, index: $0.index, isLoaded: true) }
        segments.append(contentsOf: new)
        segments.sort { $0.index < $1.index }
        refreshPageContext()
        Log.debug(Log.notebook, "notebook extended to \(segments.count) pages (\(Int(contentHeight)) units)")
        return new.count
    }

    // MARK: - Writing

    func writingBegan(inSegment segmentID: UUID) {
        isWriting = true
        // Only cancel recognition for the segment the user resumed writing in.
        // A pending OCR pass in another segment must not be lost just because
        // the Pencil crossed a segment boundary.
        Task {
            await recognitionDebouncer.cancel(key: segmentID)
            // Writing again: whatever was about to be offered is not finished.
            await offerDebouncer.cancel(key: segmentID)
        }
    }

    /// Captures the live PencilKit drawing on every canvas change without
    /// serialising it synchronously. This matters for lifecycle recovery: if
    /// iOS backgrounds the app before PencilKit delivers the normal stroke-end
    /// callback, `flush()` still knows this segment must be persisted.
    func drawingChanged(inSegment segmentID: UUID, drawing: PKDrawing) {
        guard let segment = segment(withID: segmentID) else { return }
        segment.drawing = drawing
        segment.isDirty = true
        segment.isLoaded = true
        dirtySegmentIDs.insert(segmentID)
        fileUnderToday(segment)
        scheduleAutosave()
        // Undo, redo and anything else that changes the ink without a pen
        // stroke ending must be read again too — otherwise the note keeps
        // the text of strokes that are no longer on the page. Debounced per
        // segment, so a burst of undos costs one reading.
        if !isWriting { scheduleRecognition(for: segmentID) }
    }

    /// Files a page under today, the first time anything lands on it.
    ///
    /// The check is `dayStart == nil`, not "is today different": a page keeps
    /// the day it was started forever. Writing the last line of Tuesday's page
    /// at half past midnight on Wednesday leaves it Tuesday's page, which is
    /// what the reader believes and what the page rail has been saying all
    /// along. Re-filing it under the current date would move it in the book
    /// while the pen was still on it.
    private func fileUnderToday(_ segment: LiveSegment) {
        file(segment, under: DailySummary.startOfDay(for: .now))
    }

    private func file(_ segment: LiveSegment, under day: Date) {
        guard segment.dayStart == nil, segment.hasContent else { return }
        segment.dayStart = day
        refreshPageContext()
        Task { [store] in
            await store.recordSegmentDay(segmentID: segment.id, dayStart: day)
        }
    }

    /// The pen lifted. This is the only place the notebook reacts to ink, and
    /// it does four cheap things and nothing expensive:
    ///   1. marks the segment dirty
    ///   2. records the last writing location (for Continue writing)
    ///   3. schedules an autosave
    ///   4. schedules recognition
    func writingEnded(
        inSegment segmentID: UUID,
        drawing: PKDrawing,
        interactionY: CGFloat? = nil
    ) {
        isWriting = false

        guard let segment = segment(withID: segmentID) else { return }
        segment.drawing = drawing
        segment.isDirty = true
        segment.isLoaded = true
        dirtySegmentIDs.insert(segmentID)
        fileUnderToday(segment)

        // Where the user's most recent interaction actually ended, in this
        // segment's canonical coordinates. The whole drawing's bottom is only
        // a lifecycle fallback: using it for every edit would make Continue
        // Writing jump to old ink below the line the user just changed.
        let bounds = DrawingCodec.verticalBounds(of: drawing.strokes)
        let fallbackY = bounds?.upperBound ?? 0
        let offsetY = interactionY.flatMap { $0.isFinite ? $0 : nil } ?? fallbackY
        let location = NotebookLocation(
            documentID: documentID,
            segmentID: segmentID,
            offsetY: min(offsetY, NotebookGeometry.segmentHeight)
        )

        Task { [weak self] in
            guard let self else { return }
            await self.store.recordLastWritingLocation(
                documentID: self.documentID,
                location: location,
                at: .now
            )
        }

        scheduleAutosave()
        scheduleRecognition(for: segmentID)
        Task { await ensureTrailingRunway() }
    }

    func typedTextChanged(inSegment segmentID: UUID, text: String, style: TypedTextStyle) {
        guard let segment = segment(withID: segmentID) else { return }
        segment.typedText = text
        segment.typedTextStyle = style
        segment.isDirty = true
        dirtySegmentIDs.insert(segmentID)
        fileUnderToday(segment)

        // Typing is still writing: Continue Writing should return to it even
        // when the page contains no Pencil strokes. The stable segment anchor
        // is enough; UITextView restores the caret inside that segment.
        let location = NotebookLocation(
            documentID: documentID,
            segmentID: segmentID,
            offsetY: 60
        )
        Task { [store, documentID] in
            await store.recordLastWritingLocation(documentID: documentID, location: location, at: .now)
        }

        scheduleAutosave()
        scheduleRecognition(for: segmentID)
    }

    func typedTextStyleChanged(inSegment segmentID: UUID, style: TypedTextStyle) {
        guard let segment = segment(withID: segmentID), segment.typedTextStyle != style else { return }
        segment.typedTextStyle = style
        segment.isDirty = true
        dirtySegmentIDs.insert(segmentID)
        scheduleAutosave()
    }

    /// Records where the user is looking, so reopening the notebook returns
    /// them to the same place even if they didn't write anything.
    func recordViewedLocation() {
        guard let location = location(forGlobalY: visibleRange.lowerBound) else { return }
        Task { [store, documentID] in
            await store.recordLastViewedLocation(documentID: documentID, location: location)
        }
    }

    // MARK: - Autosave

    private func scheduleAutosave() {
        Task { [weak self] in
            await self?.autosaveDebouncer.schedule { [weak self] in
                await self?.persistDirtySegments()
            }
        }
    }

    /// Serialises and writes every dirty segment. Encoding happens on a
    /// detached task; only the store write touches the model actor.
    private func persistDirtySegments() async {
        let ids = dirtySegmentIDs
        guard !ids.isEmpty else { return }
        dirtySegmentIDs.removeAll()

        var payloads: [NotebookStore.SegmentWrite] = []
        for id in ids {
            guard let segment = segment(withID: id) else { continue }
            let typed = segment.typedText
            let hasTyping = !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

            // A segment can be dirty before its ink has arrived: the keyboard
            // layer is live while the canvas is still locked, so typing marks
            // the segment long before `loadInk` lands. Its `drawing` is the
            // empty stand-in, and encoding that would write nothing over the
            // page of handwriting already on disk — the only copy of it.
            guard segment.isLoaded else {
                payloads.append(
                    NotebookStore.SegmentWrite(
                        id: id,
                        drawingData: nil,
                        typedText: typed,
                        typedTextStyle: segment.typedTextStyle,
                        hasContent: hasTyping,
                        writesDrawing: false
                    )
                )
                continue
            }

            let drawing = segment.drawing
            let data = await Task.detached(priority: .utility) {
                DrawingCodec.encode(drawing)
            }.value
            payloads.append(
                NotebookStore.SegmentWrite(
                    id: id,
                    drawingData: data,
                    typedText: typed,
                    typedTextStyle: segment.typedTextStyle,
                    hasContent: data != nil || hasTyping
                )
            )
        }

        let didPersist = await store.writeSegments(payloads)
        if didPersist {
            // A segment may have changed again while an older snapshot was
            // being encoded/saved. Only mark it clean when no newer edit is
            // already queued in `dirtySegmentIDs`.
            for id in ids where !dirtySegmentIDs.contains(id) {
                segment(withID: id)?.isDirty = false
            }
            Log.debug(Log.notebook, "autosaved \(payloads.count) segment(s)")
        } else {
            // Keep the live PKDrawing authoritative and retry after another
            // quiet period. No user ink is discarded because persistence had
            // a transient failure.
            dirtySegmentIDs.formUnion(ids)
            for id in ids { segment(withID: id)?.isDirty = true }
            Task { [weak self] in
                await self?.saveFailureRetryDebouncer.schedule { [weak self] in
                    await self?.persistDirtySegments()
                }
            }
        }
    }

    // MARK: - Recognition → notes → intelligence

    private func scheduleRecognition(for segmentID: UUID) {
        // Keyboard text does not depend on the handwriting-recognition switch,
        // so every content change reaches reconciliation. `runRecognition`
        // decides whether Vision itself should run.
        Task { [weak self] in
            await self?.recognitionDebouncer.schedule(key: segmentID) { [weak self] in
                await self?.runRecognition(for: segmentID)
            }
        }
    }

    /// The invisible part. Runs after the pen has been still long enough that
    /// the user has finished a thought, and is fully cancellable the moment
    /// they start writing again.
    private func runRecognition(for segmentID: UUID) async {
        guard let segment = segment(withID: segmentID) else { return }
        let drawing = segment.drawing

        // Keyboard text is exact source text, not OCR. Keep it in its own
        // stable note so typed and handwritten regions can coexist on one
        // segment and can be deleted/reconciled independently.
        let typed = segment.typedText.trimmingCharacters(in: .whitespacesAndNewlines)
        var typedIDs = Set<UUID>()
        if !typed.isEmpty {
            let estimatedLines = max(1, typed.split(separator: "\n", omittingEmptySubsequences: false).count)
            let location = NotebookLocation(
                documentID: documentID,
                segmentID: segmentID,
                offsetY: 60,
                offsetX: NotebookGeometry.writingMarginLeading,
                height: min(
                    NotebookGeometry.segmentHeight - 120,
                    max(NotebookGeometry.ruleHeight * 2, CGFloat(estimatedLines) * 38)
                )
            )
            let noteID = await store.upsertNote(
                documentID: documentID,
                location: location,
                recognisedText: typed,
                displayPage: segment.index + 1,
                sourceKind: .typed
            )
            if let noteID {
                typedIDs.insert(noteID)
                // Typed text is indexed locally even when handwriting reading
                // is disabled, but the Intelligence master switch still means
                // no network analysis of any writing.
                if settings.recogniseHandwriting {
                    await intelligence.enqueue(noteID: noteID)
                }
                await extractItems(from: typed, noteID: noteID)
            }
        }
        let removedTypedTasks = await store.reconcileNotes(
            documentID: documentID,
            segmentID: segmentID,
            sourceKind: .typed,
            keeping: typedIDs
        )
        cancelNotifications(for: removedTypedTasks)

        // A fully erased Pencil page can be reconciled without Vision, even
        // when recognition is disabled. This prevents erased notes lingering
        // in local search forever. For non-empty drawings, disabling
        // recognition leaves the last derived text untouched.
        if drawing.strokes.isEmpty {
            guard !Task.isCancelled, segment.drawing == drawing else { return }
        let removedHandwritingTasks = await store.reconcileNotes(
                documentID: documentID,
                segmentID: segmentID,
                sourceKind: .handwriting,
                keeping: []
            )
            cancelNotifications(for: removedHandwritingTasks)
            await refreshMarkers()
            return
        }

        guard settings.recogniseHandwriting else {
            await refreshMarkers()
            return
        }

        // 1. Group the segment's strokes into note-sized regions. A non-empty
        // drawing that produces no regions is treated as segmentation
        // uncertainty, not deletion; cached notes are preserved.
        let regions = segmentation.regions(in: drawing)
        guard !regions.isEmpty else {
            await refreshMarkers()
            return
        }

        var handwritingIDs = Set<UUID>()

        // The dated thing the region just above named, carried down the page.
        //
        // Segmentation is geometric, and rightly so — but it means a meeting
        // and the "remind me of that" written under it can end up in two
        // different notes, after which the second one names no time at all.
        // Reading the page top to bottom and handing each region what the one
        // above it was about is what keeps the reference intact.
        var carriedAnchor: NoteItemExtractor.Anchor?
        var previousRegionBottom: CGFloat?
        // The reader's own names and terms, read once per pass.
        let vocabulary = await store.recognitionVocabulary()
        var pendingOffers: [(UUID, NotebookLocation)] = []

        for region in regions {
            guard !Task.isCancelled else { return }

            // Writing separated by more than a few blank lines is a different
            // thought, not a continuation, so it inherits nothing.
            if let previousRegionBottom,
               region.bounds.minY - previousRegionBottom > NotebookGeometry.ruleHeight * 6 {
                carriedAnchor = nil
            }
            previousRegionBottom = region.bounds.maxY

            let location = NotebookLocation(
                documentID: documentID,
                segmentID: segmentID,
                offsetY: region.bounds.minY,
                offsetX: region.bounds.minX,
                height: region.bounds.height
            )

            // 2. Recognise only that region's ink, off the main thread.
            //    Which engine reads it is the recognition service's decision,
            //    not the notebook's; what comes back here is normalised text
            //    whatever answered.
            let reading = await recognition.recognise(
                drawing: drawing,
                rect: region.bounds,
                context: HandwritingRecognitionContext(
                    region: region.bounds,
                    pageIndex: segment.index + 1,
                    vocabulary: vocabulary
                )
            )
            let text = reading.text

            // A reading of ink that is no longer on the page must never be
            // saved over a newer one. Vision cannot be interrupted, so new
            // strokes, an erase or an undo can land while it works; the pass
            // that change scheduled will read the current ink instead.
            guard !Task.isCancelled, segment.drawing == drawing else { return }

            // 3. Attach the text to the note that owns this place on the page,
            //    creating the note if this is new writing. Source kind keeps
            //    keyboard text at the same coordinates from stealing the ID.
            let noteID = await store.upsertNote(
                documentID: documentID,
                location: location,
                recognisedText: text,
                displayPage: NotebookGeometry.split(
                    globalY: NotebookGeometry.segmentTop(index: segment.index) + region.bounds.minY
                ).index + 1,
                sourceKind: .handwriting
            )

            if let noteID {
                handwritingIDs.insert(noteID)

                // 3b. Say so when writing could not be read, rather than
                //     leaving a silently empty note behind.
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if looksLikeWriting(region) {
                        await store.markRegionUnrecognised(noteID: noteID, location: location)
                    }
                } else {
                    await store.clearUnrecognisedMark(noteID: noteID)
                }

                // 4. Read tasks and dates straight out of the recognised text,
                //    on this device, now. This is what puts something the
                //    reader just wrote into Today's Tasks and into the
                //    calendar suggestions without waiting for the evening.
                carriedAnchor = await extractItems(
                    from: text,
                    noteID: noteID,
                    inheriting: carriedAnchor
                )
                // 5. Ask the backend for an interpretation. Never blocking,
                //    never required, never on the writing path.
                if !text.isEmpty { await intelligence.enqueue(noteID: noteID) }

                // 6. Writing that read cleanly and yielded nothing still gets
                //    a door — but not yet. Offering it after every short pause
                //    put the chip up four or five times while a page was
                //    still being written; it is collected here and offered
                //    once the pen has been still for a few seconds.
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    pendingOffers.append((noteID, location))
                }
            } else {
                carriedAnchor = nil
            }
        }

        guard !Task.isCancelled, segment.drawing == drawing else { return }
        let removedHandwritingTasks = await store.reconcileNotes(
            documentID: documentID,
            segmentID: segmentID,
            sourceKind: .handwriting,
            keeping: handwritingIDs
        )
        cancelNotifications(for: removedHandwritingTasks)
        await refreshMarkers()
        scheduleActionableOffers(pendingOffers, in: segmentID, readingOf: drawing)
    }

    /// Offers "Add as task" once the writing has settled, and only if the
    /// page still holds the ink that was read. The store decides whether an
    /// offer is warranted and keeps at most one open in the notebook.
    private func scheduleActionableOffers(
        _ offers: [(UUID, NotebookLocation)],
        in segmentID: UUID,
        readingOf drawing: PKDrawing
    ) {
        guard !offers.isEmpty else { return }
        Task { [weak self] in
            await self?.offerDebouncer.schedule(key: segmentID) { [weak self] in
                await self?.offerIfStillCurrent(offers, in: segmentID, readingOf: drawing)
            }
        }
    }

    private func offerIfStillCurrent(
        _ offers: [(UUID, NotebookLocation)],
        in segmentID: UUID,
        readingOf drawing: PKDrawing
    ) async {
        guard !isWriting, let segment = segment(withID: segmentID), segment.drawing == drawing else { return }
        for (noteID, location) in offers {
            await store.markNoteActionable(noteID: noteID, location: location)
        }
        await refreshMarkers()
    }

    /// Swiping a margin chip away. Nothing the reader wrote is lost: the
    /// writing goes into Today's Tasks (dated, if the chip was a date) and
    /// the chip is gone. Returns what to tell the reader.
    func swipeAway(_ marker: MarginMarker) async -> String {
        guard let noteID = marker.noteID else {
            await resolveMarker(marker.id)
            return "Hidden"
        }
        switch marker.kind {
        case .unrecognised:
            await resolveMarker(marker.id)
            return "Hidden"
        case .event, .meeting:
            let schedule = await store.eventSchedule(id: marker.relatedEventID)
            _ = await store.addTaskFromDetection(
                noteID: noteID, text: marker.title,
                dueDate: schedule?.start, dueHasTime: schedule.map { !$0.isAllDay } ?? false
            )
            await resolveMarker(marker.id)
            return "Added to Tasks"
        case .task, .reminder:
            if marker.relatedTaskID == nil {
                _ = await store.addTaskFromDetection(noteID: noteID, text: marker.title)
            }
            await resolveMarker(marker.id)
            return "Kept in Tasks"
        case .manual:
            // "Add as task": the writing becomes a task, as tapping
            // "Keep as a task" in its sheet would do.
            _ = await store.addTaskFromDetection(noteID: noteID, text: marker.title)
            await resolveMarker(marker.id)
            return "Added to Tasks"
        default:
            // People, projects, important points: nothing to do, just hide it.
            await resolveMarker(marker.id)
            return "Hidden"
        }
    }

    /// Whether an unreadable region was probably *writing*.
    ///
    /// A diagram, an arrow or a box is not a failed reading, and marking every
    /// sketch "not recognised" would turn a useful admission into wallpaper.
    /// Writing is several small strokes in a wide, shallow band; a drawing is
    /// usually fewer, larger strokes in a tall one.
    private func looksLikeWriting(_ region: NoteSegmentationService.Region) -> Bool {
        guard region.strokeCount >= 3 else { return false }
        guard region.bounds.width > region.bounds.height else { return false }
        return region.bounds.height <= NotebookGeometry.ruleHeight * 2.5
    }

    /// Hands one note's text to the on-device extractor and applies the
    /// result. Always called — including for text that yields nothing — so a
    /// task withdrawn by erasing the sentence that produced it goes away.
    ///
    /// The parse itself runs off the main actor. It is only a data detector
    /// and two regexes, but nothing that isn't ink belongs on the ink path.
    ///
    /// Returns the dated thing this text ended on, for the writing below it.
    @discardableResult
    private func extractItems(
        from text: String,
        noteID: UUID,
        inheriting anchor: NoteItemExtractor.Anchor? = nil
    ) async -> NoteItemExtractor.Anchor? {
        guard settings.recogniseHandwriting else { return nil }
        let extraction = await Task.detached(priority: .utility) {
            NoteItemExtractor.extract(from: text, inheriting: anchor)
        }.value
        await store.applyLocalExtraction(extraction, to: noteID)
        return extraction.trailingAnchor
    }

    // MARK: - Deleting

    /// Deletes a note *and* the writing it was derived from.
    ///
    /// A note is a region of the notebook rather than a file, so deleting only
    /// the record would be a lie: the strokes would still be on the page and
    /// the next recognition pass would produce the note again. So this erases
    /// the ink inside the note's region — or the segment's typed text — and
    /// then removes the derived note, its tasks, its dates and its glyphs.
    ///
    /// It runs through the engine rather than the store because the engine
    /// owns the live `PKDrawing` for a loaded segment. Rewriting the archived
    /// ink behind its back would simply be overwritten by the next autosave.
    ///
    /// This cannot be undone from here, which is why the only caller asks
    /// first.
    @discardableResult
    func deleteNote(_ noteID: UUID) async -> Bool {
        guard let snapshot = await store.noteDescriptor(id: noteID) else { return false }

        if let location = snapshot.location, location.documentID == documentID {
            await eraseWriting(for: snapshot, at: location)
        }

        let removedTaskIDs = await store.deleteNote(id: noteID)
        cancelNotifications(for: removedTaskIDs)
        await refreshMarkers()
        Log.info(Log.notebook, "deleted note \(Log.tag(noteID)) and its writing")
        return true
    }

    /// Removes the source the note was derived from, and nothing else on the
    /// page. A stroke counts as part of the region when its middle lies
    /// inside it, so a long descender or a margin line that merely passes
    /// through a neighbouring note is not taken with it.
    private func eraseWriting(for snapshot: NoteSnapshot, at location: NotebookLocation) async {
        let segmentID = location.segmentID
        guard segments.contains(where: { $0.id == segmentID }) else { return }

        if snapshot.sourceKind == .typed {
            guard let segment = segment(withID: segmentID), !segment.typedText.isEmpty else { return }
            segment.typedText = ""
            segment.isDirty = true
            dirtySegmentIDs.insert(segmentID)
            await persistDirtySegments()
            return
        }

        // Ink has to be read off disk before it can be edited, or an unloaded
        // segment would be "erased" by writing an empty drawing over it.
        await loadInk(for: segmentID)
        guard let segment = segment(withID: segmentID), !segment.drawing.strokes.isEmpty else { return }

        let region = location.offsetY ... (location.offsetY + max(location.height, 1))
        let kept = segment.drawing.strokes.filter { stroke in
            let box = stroke.renderBounds
            let middle = box.midY
            return !region.contains(middle)
        }
        guard kept.count != segment.drawing.strokes.count else { return }

        segment.drawing = PKDrawing(strokes: kept)
        segment.isDirty = true
        segment.isLoaded = true
        dirtySegmentIDs.insert(segmentID)
        await persistDirtySegments()

        // Whatever is left in that segment is still the reader's writing, so
        // let the normal pass re-derive it rather than assuming it is gone.
        scheduleRecognition(for: segmentID)
    }

    // MARK: - Margin markers
    //
    // Markers are derived state. The store owns detections; this is only the
    // resolved-to-a-position view of the unresolved ones. A detection whose
    // address no longer names a segment in this document simply has no glyph
    // — it is never deleted for being unplaceable.

    /// Rebuilds the margin glyph list from the store's unresolved detections.
    func refreshMarkers() async {
        guard settings.recogniseHandwriting else {
            markers = []
            return
        }
        let detections = await store.loadUnresolvedDetections(documentID: documentID)
        markers = detections
            .compactMap { detection -> MarginMarker? in
                guard
                    let location = detection.location,
                    let y = globalY(for: location)
                else { return nil }
                return MarginMarker(
                    id: detection.id,
                    kind: detection.kind,
                    title: detection.title,
                    subtitle: detection.subtitle,
                    globalY: y,
                    noteID: detection.noteID,
                    relatedEventID: detection.relatedEventID,
                    relatedTaskID: detection.relatedTaskID
                )
            }
            .sorted { $0.globalY < $1.globalY }
    }

    /// Marks one detection handled. The glyph goes immediately rather than on
    /// the next refresh, so a tap never leaves a chip behind.
    func resolveMarker(_ id: UUID) async {
        markers.removeAll { $0.id == id }
        await store.resolveDetection(id: id)
    }

    private func cancelNotifications(for taskIDs: [UUID]) {
        guard let notificationService else { return }
        for taskID in taskIDs { notificationService.cancel(taskID: taskID) }
    }

    // MARK: - Jumping

    /// Requests a move to a stable notebook address.
    ///
    /// If the address names a segment this document no longer has — which
    /// should not happen, but a corrupt store or a restored backup could
    /// produce it — we say so rather than silently scrolling to the top.
    @discardableResult
    func requestJump(to location: NotebookLocation, focus: Bool, animated: Bool = true) -> Bool {
        guard location.documentID == documentID else { return false }
        guard let y = globalY(for: location) else {
            Log.error(Log.notebook, "jump target \(location.debugSummary) not present in document")
            return false
        }
        pendingJump = NotebookJump(
            globalY: y,
            height: location.height,
            animated: animated,
            shouldFocus: focus
        )
        return true
    }

    /// Restores the last place the user actually wrote. Used by "Continue writing".
    func requestContinueWriting() async -> Bool {
        guard let location = await store.lastWritingLocation(documentID: documentID) else {
            // Nothing written yet: land at the top of a fresh notebook, which
            // is the honest answer rather than a fake position.
            pendingJump = NotebookJump(globalY: 0, height: 0, animated: false, shouldFocus: false)
            return false
        }
        return requestJump(to: location, focus: false, animated: false)
    }

    /// Restores the last place the user was looking.
    func requestRestoreLastViewed() async {
        guard let location = await store.lastViewedLocation(documentID: documentID),
              let y = globalY(for: location) else { return }
        pendingJump = NotebookJump(globalY: y, height: 0, animated: false, shouldFocus: false)
    }

    func consumeJump() -> NotebookJump? {
        defer { pendingJump = nil }
        return pendingJump
    }

    /// Called by the scroll host once a focus jump has landed.
    func beginFocus(range: ClosedRange<CGFloat>) {
        focusedNoteRange = range
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            self?.focusedNoteRange = nil
        }
    }

    // MARK: - Scrollbar control

    /// Drives the notebook from the custom scrollbar. `progress` is 0…1 of the
    /// scrollable range, which is what a scrollbar thumb naturally expresses.
    func scrub(toProgress progress: Double) {
        let maxScroll = max(0, contentHeight - viewportHeight)
        let target = CGFloat(min(1, max(0, progress))) * maxScroll
        pendingJump = NotebookJump(globalY: target, height: 0, animated: false, shouldFocus: false, isScrub: true)
    }
}

// MARK: - Supporting values

/// A requested move within the notebook.
struct NotebookJump: Equatable {
    /// Where to go, in global notebook units.
    let globalY: CGFloat
    /// Height of the region, so the host can frame it rather than pin its top edge.
    let height: CGFloat
    let animated: Bool
    let shouldFocus: Bool
    /// Scrubs come from the scrollbar and are positioned exactly, not framed.
    var isScrub: Bool = false
}

/// What the page rail knows about where the reader currently is.
struct NotebookPageContext: Equatable {
    /// Zero-based page index in the whole book.
    var pageIndex: Int = 0
    /// How many pages the book currently has, runway included.
    var pageCount: Int = 1
    /// The day this page is filed under. For blank runway this is today,
    /// because writing here is what would file it.
    var day: Date = DailySummary.startOfDay(for: .now)
    /// False while the page is still blank runway.
    var isDated: Bool = false
    /// Position of this page within its day, 1-based.
    var pageInDay: Int = 1
    /// How many pages that day has.
    var pagesInDay: Int = 1
    var hasPrevious: Bool = false
    /// Whether there is a page ahead that somebody has already written on.
    /// When there isn't, turning forward means starting a new page, and the
    /// rail says so with a + instead of a ›.
    var hasNextWrittenPage: Bool = false

    /// Whether the reader is sitting on a page nobody has started yet.
    var isOnNewPage: Bool { !isDated }
}

/// A margin glyph, resolved to a position on the current page.
struct MarginMarker: Identifiable, Equatable {
    let id: UUID
    let kind: DetectionKind
    let title: String
    let subtitle: String
    let globalY: CGFloat
    let noteID: UUID?
    let relatedEventID: UUID?
    let relatedTaskID: UUID?
}
