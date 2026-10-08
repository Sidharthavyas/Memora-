//
//  NotebookHostController.swift
//  Memora
//
//  The scrolling machinery of the infinite notebook.
//
//  Structure
//  ---------
//      sheetShadow                        — the book's shadow, nothing else
//      UIScrollView                       — the book: owns scrolling, rounded
//                                           at the top, clipped, in points
//        └ zoomHost                       — sized paperWidth·s × contentHeight·s
//            └ paperContainer             — sized paperWidth × contentHeight
//                 (anchor 0,0 · scaled by s)
//                 ├ PaperView ×3          — one ruled sheet per live page
//                 └ SegmentCanvasView ×3  — live PencilKit canvases, recycled
//
//  Pages, not a scroll
//  -------------------
//  The paper used to be one continuous tiled surface running the whole height
//  of the document, with the canvases butted edge to edge beneath it. The
//  boundary between two canvases therefore fell in the middle of unbroken
//  paper, where nobody could see it and everybody wrote across it.
//
//  Now each page gets its own `PaperView`, sized to that page and separated
//  from its neighbours by `NotebookGeometry.pageGutter` of bare desk. The
//  canvases clip to their own sheet. A page boundary is a thing you can see,
//  and there is nothing to write on between two pages, so the question of
//  what happens when you write across one stops arising.
//
//  `paperContainer` is in *notebook units* and is scaled by a top-left
//  anchored layer transform. That is the whole reason handwriting survives
//  rotation, Split View, Stage Manager, a different device and pinch-zoom:
//  PencilKit only ever sees the canonical coordinate space, and the scale
//  lives entirely in the presentation layer.
//
//  Why not one enormous canvas
//  ---------------------------
//  Three live canvases of one segment each is roughly eleven viewports of
//  runway on an 11-inch iPad. Memory stays flat through an arbitrarily long
//  writing session, because the number of live canvases never grows — only
//  the number of *stored* segments does, and those are just archived ink on
//  disk until they come back into view.
//

import UIKit
import PencilKit

@MainActor
final class NotebookHostController: UIViewController {

    // MARK: - Injected

    private let engine: NotebookEngine
    private var toolState: NotebookToolState
    private var settings: AppSettings
    private var appearance: MemoraAppearance

    /// Reports geometry back to SwiftUI so the margin glyphs, the scrollbar
    /// and the focus highlight can position themselves against real scroll state.
    var onViewportChange: ((NotebookViewport) -> Void)?
    /// Hover information is bridged to SwiftUI so the user sees the nib before
    /// touching the page. Coordinates are in this controller's view.
    var onPencilHover: ((CGPoint?, CGFloat, CGFloat) -> Void)?

    init(
        engine: NotebookEngine,
        toolState: NotebookToolState,
        settings: AppSettings,
        appearance: MemoraAppearance
    ) {
        self.engine = engine
        self.toolState = toolState
        self.settings = settings
        self.appearance = appearance
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: - Views

    private let scrollView = UIScrollView()
    private let zoomHost = UIView()
    /// The desk the pages sit on. Holds no paper of its own — every sheet is
    /// a `PaperView` in `livePapers`, and what shows between them is this.
    private let paperContainer = UIView()

    /// Draws the segment boundaries and each live canvas's input state over
    /// the page. Added only while the Settings switch is on, never takes a
    /// touch, and changes nothing about how the notebook behaves.
    private var diagnostics: NotebookDiagnosticsView?

    /// Sits directly behind the scroll view, same frame, and does nothing but
    /// cast the sheet's shadow. The scroll view has to clip its own content to
    /// the rounded corners, and a clipping view cannot draw a shadow outside
    /// itself, so the two jobs need two views.
    private let sheetShadow = UIView()

    /// One ruled sheet per live page, keyed the same way as the canvases.
    /// Pooled for the same reason: scrolling must not allocate.
    private var livePapers: [UUID: PaperView] = [:]
    private var paperPool: [PaperView] = []

    /// Live canvases, keyed by the segment they are currently bound to.
    private var liveCanvases: [UUID: SegmentCanvasView] = [:]
    /// Canvases waiting to be reused. Recycling avoids allocating a new
    /// PencilKit render surface every time the user scrolls a segment.
    private var canvasPool: [SegmentCanvasView] = []

    /// Native keyboard text layers share the same virtualised window and
    /// canonical segment coordinates as PencilKit.
    private var liveTextViews: [UUID: SegmentTextView] = [:]
    private var textViewPool: [SegmentTextView] = []
    private var activeTypingSegmentID: UUID?

    /// The segment the reader most recently put a stroke into. Undo needs a
    /// deterministic answer when nothing holds first responder.
    private var lastWrittenSegmentID: UUID?

    /// Presentation scale: notebook units → points.
    private var scale: CGFloat = 1
    private var fitScale: CGFloat = 1

    /// Guards against re-entrant layout while we are adjusting geometry.
    private var isAdjustingGeometry = false

    private var pencilInteraction: PencilInteractionController?

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()

        view.clipsToBounds = true

        scrollView.delegate = self
        scrollView.alwaysBounceVertical = true
        scrollView.alwaysBounceHorizontal = false
        scrollView.showsVerticalScrollIndicator = false      // the approved design has its own
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.keyboardDismissMode = .interactive
        scrollView.decelerationRate = .normal
        syncScrollGesture()

        // The page is a sheet on the app's background, not a second screen.
        // Rounded at the top, running off the bottom edge under the toolbar,
        // because a document you are still writing into does not end.
        sheetShadow.layer.shadowColor = UIColor.black.cgColor
        sheetShadow.layer.shadowOpacity = 0.10
        sheetShadow.layer.shadowRadius = 18
        sheetShadow.layer.shadowOffset = CGSize(width: 0, height: 6)
        view.addSubview(sheetShadow)

        scrollView.layer.cornerCurve = .continuous
        scrollView.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        scrollView.clipsToBounds = true
        view.addSubview(scrollView)

        zoomHost.addSubview(paperContainer)
        scrollView.addSubview(zoomHost)

        // Top-left anchored scaling. Children stay in notebook units.
        paperContainer.layer.anchorPoint = .zero
        paperContainer.layer.position = .zero

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.delegate = self
        scrollView.addGestureRecognizer(pinch)

        pencilInteraction = PencilInteractionController(view: view, toolState: toolState, settings: settings)
        pencilInteraction?.onHoverChange = { [weak self] point, altitude, roll in
            self?.onPencilHover?(point, altitude, roll)
        }
        pencilInteraction?.onPalette = { [weak self] in
            guard let self else { return }
            self.toolState.isChromeHidden = false
        }
        pencilInteraction?.onUndo = { [weak self] in self?.performUndo() }
        pencilInteraction?.install()

        applyAppearance()
    }

    /// How a page is painted and how far it lifts off the desk.
    ///
    /// The shadow is in *notebook units* like everything else inside
    /// `paperContainer`, so it scales with the page instead of growing
    /// heavier as the reader zooms in.
    private var pageAppearance: (
        paper: UIColor,
        rule: UIColor,
        edge: UIColor,
        shadow: (color: UIColor, radius: CGFloat, opacity: Float)
    ) {
        let tokens = MemoraTokens(appearance)
        return (
            paper: UIColor(tokens.paper),
            rule: UIColor(tokens.rule),
            edge: UIColor(tokens.paperEdge),
            shadow: (
                // Black in both appearances, like the book's own shadow.
                // `tokens.ink` is the *pen*, and in the dark that is very
                // nearly white — a page lit from behind rather than a page
                // lying on something.
                color: .black,
                radius: 22,
                // Paper on a desk, not a card on a table.
                opacity: appearance.isDark ? 0.42 : 0.11
            )
        )
    }

    /// Applies that treatment to one page's sheet.
    private func paint(_ paper: PaperView) {
        let look = pageAppearance
        paper.apply(
            paper: look.paper,
            rule: look.rule,
            edge: look.edge,
            shadow: look.shadow,
            zoomScale: scale
        )
    }

    /// How far the sheet is inset from the window edge at this density.
    private var sheetInset: CGFloat {
        switch appearance.density {
        case .regular: return NotebookGeometry.sheetInset
        case .narrow:  return NotebookGeometry.sheetInsetNarrow
        case .phone:   return NotebookGeometry.sheetInsetPhone
        }
    }

    /// The sheet's frame: inset at the sides and top, running off the bottom.
    private var sheetFrame: CGRect {
        let inset = sheetInset
        let top = view.safeAreaInsets.top + inset
        return CGRect(
            x: inset,
            y: top,
            width: max(1, view.bounds.width - inset * 2),
            height: max(1, view.bounds.height - top)
        )
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()

        let sheet = sheetFrame
        scrollView.frame = sheet
        scrollView.layer.cornerRadius = NotebookGeometry.sheetCornerRadius
        sheetShadow.frame = sheet
        sheetShadow.layer.shadowPath = UIBezierPath(
            roundedRect: CGRect(origin: .zero, size: sheet.size),
            byRoundingCorners: [.topLeft, .topRight],
            cornerRadii: CGSize(
                width: NotebookGeometry.sheetCornerRadius,
                height: NotebookGeometry.sheetCornerRadius
            )
        ).cgPath

        let available = max(1, sheet.width)
        let newFit = available / NotebookGeometry.paperWidth

        if abs(newFit - fitScale) > 0.0001 {
            // The window changed size. Preserve the user's place in the
            // *notebook*, not their pixel offset — otherwise resizing a
            // Split View would silently move their page.
            let anchorGlobalY = currentGlobalY()
            let wasAtFit = abs(scale - fitScale) < 0.01
            fitScale = newFit
            scale = wasAtFit ? newFit : min(max(scale, newFit), newFit * NotebookGeometry.maxZoomFactor)
            applyGeometry()
            setGlobalY(anchorGlobalY, animated: false)
        } else {
            applyGeometry()
        }

        refreshLiveWindow()
        publishViewport()
    }

    // MARK: - Geometry

    private var contentHeightUnits: CGFloat { engine.contentHeight }

    /// Applies the current scale + content height to the view hierarchy.
    /// Existing segment origins never change, so this can never move content
    /// under the user's pen.
    private func applyGeometry() {
        isAdjustingGeometry = true
        defer { isAdjustingGeometry = false }

        let units = contentHeightUnits
        paperContainer.bounds = CGRect(x: 0, y: 0, width: NotebookGeometry.paperWidth, height: units)
        paperContainer.layer.position = .zero
        paperContainer.layer.transform = CATransform3DMakeScale(scale, scale, 1)

        let scaledSize = CGSize(width: NotebookGeometry.paperWidth * scale, height: units * scale)
        zoomHost.frame = CGRect(origin: .zero, size: scaledSize)
        scrollView.contentSize = scaledSize

        for (id, paper) in livePapers {
            guard let segment = engine.segment(withID: id) else { continue }
            paper.frame = frame(forSegmentIndex: segment.index)
            paint(paper)
        }

        for (id, canvas) in liveCanvases {
            guard let segment = engine.segment(withID: id) else { continue }
            canvas.frame = frame(forSegmentIndex: segment.index)
            canvas.updateRenderScale(zoomScale: scale)
        }
        for (id, textView) in liveTextViews {
            guard let segment = engine.segment(withID: id) else { continue }
            textView.frame = frame(forSegmentIndex: segment.index)
        }
    }

    private func frame(forSegmentIndex index: Int) -> CGRect {
        CGRect(
            x: 0,
            y: NotebookGeometry.segmentTop(index: index),
            width: NotebookGeometry.paperWidth,
            height: NotebookGeometry.segmentHeight
        )
    }

    /// Where the top of the viewport currently is, in notebook units.
    private func currentGlobalY() -> CGFloat {
        max(0, scrollView.contentOffset.y / max(scale, 0.0001))
    }

    private func viewportHeightUnits() -> CGFloat {
        max(1, scrollView.bounds.height / max(scale, 0.0001))
    }

    /// Moves the notebook to a global notebook position.
    func setGlobalY(_ y: CGFloat, animated: Bool) {
        let maxOffset = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        let target = min(max(0, y * scale), maxOffset)
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: target), animated: animated)
    }

    // MARK: - Jumps

    /// Frames a region rather than pinning its top edge to the top of the
    /// screen: a note reads better with a little air above it, and a short
    /// note should be centred rather than stuck under the status bar.
    func performJump(_ jump: NotebookJump) {
        let viewport = viewportHeightUnits()

        let target: CGFloat
        if jump.isScrub {
            target = jump.globalY
        } else if jump.height > 0, jump.height < viewport * 0.7 {
            // Short note: centre it.
            target = jump.globalY - (viewport - jump.height) / 2
        } else {
            // Long note, or a bare position: put it just below the top edge.
            target = jump.globalY - viewport * 0.12
        }

        // If the destination is beyond the current end of the notebook — for
        // instance a location restored from a backup — grow the notebook until
        // it can actually be reached, then scroll.
        Task { [weak self] in
            guard let self else { return }
            var guard_ = 0
            while jump.globalY + viewport > self.engine.contentHeight, guard_ < 64 {
                let added = await self.engine.extendNotebook()
                if added == 0 { break }
                guard_ += 1
            }
            self.applyGeometry()
            self.setGlobalY(max(0, target), animated: jump.animated)
            self.refreshLiveWindow()
            self.publishViewport()

            if jump.shouldFocus, jump.height > 0 {
                self.engine.beginFocus(range: jump.globalY ... (jump.globalY + jump.height))
            }
        }
    }

    // MARK: - Live window (virtualisation)

    /// Ensures exactly the segments near the viewport have live canvases, and
    /// that everything else has been flushed and recycled.
    private func refreshLiveWindow() {
        let top = currentGlobalY()
        let bottom = top + viewportHeightUnits()

        let firstVisible = NotebookGeometry.split(globalY: top).index
        let lastVisible = NotebookGeometry.split(globalY: max(top, bottom - 0.5)).index

        let lo = max(0, firstVisible - NotebookGeometry.liveSegmentPadding)
        let hi = lastVisible + NotebookGeometry.liveSegmentPadding

        let wanted = engine.segments.filter { $0.index >= lo && $0.index <= hi }
        let wantedIDs = Set(wanted.map(\.id))

        // Retire views that have left the window. Snapshot IDs first: mutating
        // a Dictionary while iterating it can trap at runtime.
        let canvasIDsToRetire = liveCanvases.keys.filter { !wantedIDs.contains($0) }
        for id in canvasIDsToRetire {
            if let canvas = liveCanvases.removeValue(forKey: id) { retire(canvas) }
        }
        let textIDsToRetire = liveTextViews.keys.filter { !wantedIDs.contains($0) }
        for id in textIDsToRetire {
            if let textView = liveTextViews.removeValue(forKey: id) { retire(textView) }
        }
        let paperIDsToRetire = livePapers.keys.filter { !wantedIDs.contains($0) }
        for id in paperIDsToRetire {
            if let paper = livePapers.removeValue(forKey: id) { retire(paper) }
        }

        // Bring in canvases that have entered it.
        for segment in wanted where liveCanvases[segment.id] == nil {
            // The sheet first, so it is behind everything that goes on it.
            let paper = dequeuePaper()
            paper.frame = frame(forSegmentIndex: segment.index)
            paint(paper)
            paperContainer.addSubview(paper)
            livePapers[segment.id] = paper

            let canvas = dequeueCanvas()
            canvas.frame = frame(forSegmentIndex: segment.index)
            paperContainer.addSubview(canvas)
            liveCanvases[segment.id] = canvas

            let textView = dequeueTextView()
            textView.frame = frame(forSegmentIndex: segment.index)
            paperContainer.addSubview(textView)
            liveTextViews[segment.id] = textView
            installText(segment: segment, into: textView)

            if segment.isLoaded {
                install(segment: segment, into: canvas)
            } else {
                // Ink for this segment has not been read off disk yet. Bind an
                // empty presentation immediately, but keep Pencil input disabled
                // until the archived PKDrawing is installed. Letting the user
                // edit a blank placeholder could race the load and lose either
                // old or new ink. Padding normally loads a segment before it
                // reaches the visible viewport, so this safety gate is brief.
                install(segment: segment, into: canvas)
                let segmentID = segment.id
                Task { [weak self] in
                    guard let self else { return }
                    await self.engine.loadInk(for: segmentID)
                    guard let live = self.engine.segment(withID: segmentID),
                          let canvas = self.liveCanvases[segmentID],
                          canvas.segmentID == segmentID else { return }
                    self.install(segment: live, into: canvas)
                    self.refreshDiagnostics()
                }
            }
        }

        refreshDiagnostics()
    }

    // MARK: - Diagnostics overlay

    /// Puts the overlay in sync with the Settings switch and with what the
    /// live window currently looks like.
    private func refreshDiagnostics() {
        guard settings.showsNotebookDiagnostics, AppConfig.current.showsDebugTools else {
            diagnostics?.removeFromSuperview()
            diagnostics = nil
            return
        }

        let overlay: NotebookDiagnosticsView
        if let existing = diagnostics {
            overlay = existing
        } else {
            overlay = NotebookDiagnosticsView(frame: .zero)
            view.addSubview(overlay)
            diagnostics = overlay
        }

        // On the controller's own view, at viewport size. Inside
        // `paperContainer` it would be the height of the whole notebook, which
        // is far past what UIKit will back with a bitmap — it drew nothing.
        view.bringSubviewToFront(overlay)
        overlay.frame = view.bounds

        let states: [NotebookDiagnosticsView.CanvasState] = liveCanvases.compactMap { id, canvas in
            guard let segment = engine.segment(withID: id) else { return nil }
            return NotebookDiagnosticsView.CanvasState(
                segmentIndex: segment.index,
                frame: paperContainer.convert(canvas.frame, to: view),
                isLoaded: segment.isLoaded,
                acceptsInput: canvas.isUserInteractionEnabled
            )
        }
        .sorted { $0.segmentIndex < $1.segmentIndex }

        overlay.update(
            states: states,
            totalHeight: view.bounds.height,
            gutterHeight: NotebookGeometry.pageGutter * scale
        )
    }

    private func install(segment: NotebookEngine.LiveSegment, into canvas: SegmentCanvasView) {
        let shape = ToolResolver(
            tool: .pen,
            colorIndex: toolState.colorIndex,
            size: toolState.size,
            isDark: appearance.isDark
        )
        canvas.bind(
            segmentID: segment.id,
            drawing: segment.drawing,
            tool: toolState.resolvedTool(isDark: appearance.isDark),
            allowsFingerDrawing: toolState.allowsFingerDrawing,
            shapeKind: toolState.shapeKind,
            shapeInk: shape.shapeInk,
            shapeWidth: shape.resolvedWidth,
            shapeModeEnabled: toolState.tool == .shapes && !toolState.isTypingMode,
            barrelRollEnabled: settings.barrelRollEnabled
        )
        canvas.isUserInteractionEnabled = segment.isLoaded && !toolState.isTypingMode
        canvas.isRulerActive = toolState.isRulerActive
        canvas.overrideUserInterfaceStyle = appearance.isDark ? .dark : .light
        canvas.updateRenderScale(zoomScale: scale)
    }

    private func installText(segment: NotebookEngine.LiveSegment, into textView: SegmentTextView) {
        textView.bind(
            segmentID: segment.id,
            text: segment.typedText,
            style: segment.typedTextStyle,
            isTypingMode: toolState.isTypingMode,
            inkColor: UIColor(MemoraTokens(appearance).ink)
        )
    }

    private func dequeuePaper() -> PaperView {
        if let reused = paperPool.popLast() { return reused }
        return PaperView(frame: .zero)
    }

    private func dequeueCanvas() -> SegmentCanvasView {
        if let reused = canvasPool.popLast() { return reused }
        let canvas = SegmentCanvasView(frame: .zero)
        canvas.segmentDelegate = self
        return canvas
    }

    private func dequeueTextView() -> SegmentTextView {
        if let reused = textViewPool.popLast() { return reused }
        let textView = SegmentTextView(frame: .zero)
        textView.segmentTextDelegate = self
        return textView
    }

    /// Flushes a canvas's ink back into the engine before recycling it, so a
    /// segment scrolling out of view can never lose the last stroke.
    private func retire(_ canvas: SegmentCanvasView) {
        if let (id, drawing) = canvas.unbind(),
           engine.segment(withID: id)?.isDirty == true {
            // `drawingChanged` already captured every live edit. Only finish a
            // dirty segment here; merely scrolling a clean canvas off-screen
            // must not overwrite the persisted Continue-Writing location.
            engine.writingEnded(inSegment: id, drawing: drawing)
        }
        canvas.removeFromSuperview()
        if canvasPool.count < 4 { canvasPool.append(canvas) }
    }

    private func retire(_ paper: PaperView) {
        paper.removeFromSuperview()
        if paperPool.count < 4 { paperPool.append(paper) }
    }

    private func retire(_ textView: SegmentTextView) {
        if textView.segmentID == activeTypingSegmentID { activeTypingSegmentID = nil }
        textView.unbind()
        textView.removeFromSuperview()
        if textViewPool.count < 4 { textViewPool.append(textView) }
    }

    // MARK: - Tools + appearance

    /// Reserves the first finger for ink wherever a finger can draw.
    ///
    /// With a Pencil there is no contest: the Pencil writes and a finger
    /// scrolls. Where the finger is the pen — an iPhone, an iPad with no
    /// Pencil, the Simulator — a one-finger drag is ambiguous, and the scroll
    /// view wins it, because a pan recognizer claims the touch as soon as it
    /// passes its slop threshold and PencilKit's stroke loses. That reads as
    /// the page bolting away mid-word.
    ///
    /// Two fingers to scroll is what the notebook's own toast already promises
    /// when trackpad writing is switched on, and what Notes does under a
    /// Pencil, so this makes the gesture match the sentence.
    private func syncScrollGesture() {
        scrollView.panGestureRecognizer.minimumNumberOfTouches =
            toolState.allowsFingerDrawing && !toolState.isTypingMode ? 2 : 1
    }

    func update(toolState: NotebookToolState, settings: AppSettings, appearance: MemoraAppearance) {
        let appearanceChanged = appearance != self.appearance
        self.toolState = toolState
        self.settings = settings
        self.appearance = appearance
        pencilInteraction?.toolState = toolState
        pencilInteraction?.settings = settings
        syncScrollGesture()
        refreshDiagnostics()

        let tool = toolState.resolvedTool(isDark: appearance.isDark)
        let shape = ToolResolver(
            tool: .pen,
            colorIndex: toolState.colorIndex,
            size: toolState.size,
            isDark: appearance.isDark
        )
        for canvas in liveCanvases.values {
            canvas.update(
                tool: tool,
                allowsFingerDrawing: toolState.allowsFingerDrawing,
                isRulerActive: toolState.isRulerActive,
                shapeKind: toolState.shapeKind,
                shapeInk: shape.shapeInk,
                shapeWidth: shape.resolvedWidth,
                shapeModeEnabled: toolState.tool == .shapes && !toolState.isTypingMode,
                barrelRollEnabled: settings.barrelRollEnabled
            )
            let isLoaded = canvas.segmentID.flatMap { engine.segment(withID: $0)?.isLoaded } ?? false
            canvas.isUserInteractionEnabled = isLoaded && !toolState.isTypingMode
            canvas.overrideUserInterfaceStyle = appearance.isDark ? .dark : .light
        }

        let textInk = UIColor(MemoraTokens(appearance).ink)
        for (id, textView) in liveTextViews {
            textView.setTypingMode(toolState.isTypingMode)
            if id == activeTypingSegmentID {
                if let segment = engine.segment(withID: id), segment.typedTextStyle != toolState.typingStyle {
                    engine.typedTextStyleChanged(inSegment: id, style: toolState.typingStyle)
                }
                textView.apply(style: toolState.typingStyle, inkColor: textInk)
            } else if let segment = engine.segment(withID: id) {
                textView.apply(style: segment.typedTextStyle, inkColor: textInk)
            }
        }
        if !toolState.isTypingMode { activeTypingSegmentID = nil }
        if appearanceChanged { applyAppearance() }
    }

    private func applyAppearance() {
        let tokens = MemoraTokens(appearance)
        // The scroll view is the desk the pages lie on, not a page itself.
        // It has to be the desk colour rather than paper, because what shows
        // through the gutter between two pages is exactly this.
        scrollView.backgroundColor = UIColor(tokens.bg)
        sheetShadow.backgroundColor = UIColor(tokens.bg)
        paperContainer.backgroundColor = .clear
        // The app's own background is what the book sits on.
        view.backgroundColor = UIColor(tokens.bg)
        // A hairline edge, the same one every other surface in Memora has.
        scrollView.layer.borderWidth = 0.5
        scrollView.layer.borderColor = UIColor(tokens.paperEdge).cgColor
        sheetShadow.layer.shadowOpacity = appearance.isDark ? 0.34 : 0.10
        for paper in livePapers.values { paint(paper) }
        let textInk = UIColor(tokens.ink)
        for (id, textView) in liveTextViews {
            let style = engine.segment(withID: id)?.typedTextStyle ?? .default
            textView.apply(style: id == activeTypingSegmentID ? toolState.typingStyle : style, inkColor: textInk)
        }
        overrideUserInterfaceStyle = appearance.isDark ? .dark : .light
    }

    /// Grows the view hierarchy after the engine appended segments.
    func notebookDidExtend() {
        applyGeometry()
        refreshLiveWindow()
        publishViewport()
    }

    // MARK: - Undo / redo
    //
    // Undo is PencilKit's own, routed through the responder chain so it
    // behaves exactly like undo in Notes — including three-finger swipe and
    // the ⌘Z shortcut — rather than a bespoke stroke stack.

    func performUndo() {
        undoManagerForNotebook()?.undo()
    }

    func performRedo() {
        undoManagerForNotebook()?.redo()
    }

    var canUndo: Bool { undoManagerForNotebook()?.canUndo ?? false }
    var canRedo: Bool { undoManagerForNotebook()?.canRedo ?? false }

    private func undoManagerForNotebook() -> UndoManager? {
        // Typing mode participates in the same toolbar/keyboard undo contract
        // as PencilKit. Prefer whichever native editor currently owns focus.
        if let focusedText = liveTextViews.values.first(where: { $0.isFirstResponder }) {
            return focusedText.undoManager
        }
        if let focusedCanvas = liveCanvases.values.first(where: { $0.isFirstResponder }) {
            return focusedCanvas.undoManager
        }
        // Nothing has focus, so fall back to the page the reader last wrote
        // on. This used to be `liveCanvases.values.first`, and `liveCanvases`
        // is a Dictionary — whose `values` have no defined order. Undo went to
        // an arbitrary one of the three live pages, so it could take back a
        // stroke on a page the reader was not even looking at, and take back
        // nothing on the one they were.
        if let id = lastWrittenSegmentID, let canvas = liveCanvases[id] {
            return canvas.undoManager
        }
        // Still nothing written this session: the page nearest the middle of
        // the viewport is the one the reader is looking at, and unlike
        // dictionary order it is the same answer every time.
        let centre = currentGlobalY() + viewportHeightUnits() / 2
        let nearest = liveCanvases.values.min { a, b in
            abs(a.frame.midY - centre) < abs(b.frame.midY - centre)
        }
        return nearest?.undoManager ?? undoManager
    }

    // MARK: - Zoom

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        guard gesture.numberOfTouches >= 2 || gesture.state != .began else { return }

        switch gesture.state {
        case .began, .changed:
            let minScale = fitScale * NotebookGeometry.minZoomFactor
            let maxScale = fitScale * NotebookGeometry.maxZoomFactor
            let proposed = min(max(scale * gesture.scale, minScale), maxScale)
            guard abs(proposed - scale) > 0.0001 else { gesture.scale = 1; return }

            // Keep the point under the user's fingers where it is.
            let pivot = gesture.location(in: scrollView)
            let unitPivot = CGPoint(x: pivot.x / scale, y: pivot.y / scale)

            scale = proposed
            applyGeometry()

            let newPivot = CGPoint(x: unitPivot.x * scale, y: unitPivot.y * scale)
            // Where the fingers are inside the *scroll view's* viewport. Since
            // the sheet is inset, this is no longer the same as the location in
            // the controller's view — using that would drift the page by the
            // inset on every pinch.
            let anchorInViewport = CGPoint(
                x: pivot.x - scrollView.contentOffset.x,
                y: pivot.y - scrollView.contentOffset.y
            )
            var offset = CGPoint(
                x: newPivot.x - anchorInViewport.x,
                y: newPivot.y - anchorInViewport.y
            )
            offset.x = min(max(0, offset.x), max(0, scrollView.contentSize.width - scrollView.bounds.width))
            offset.y = min(max(0, offset.y), max(0, scrollView.contentSize.height - scrollView.bounds.height))
            scrollView.contentOffset = offset

            gesture.scale = 1
            refreshLiveWindow()
            publishViewport()

        case .ended, .cancelled, .failed:
            refreshLiveWindow()
            publishViewport()

        default:
            break
        }
    }

    // MARK: - Viewport reporting

    private func publishViewport() {
        refreshDiagnostics()
        let top = currentGlobalY()
        let height = viewportHeightUnits()
        let sheet = sheetFrame
        let viewport = NotebookViewport(
            scale: scale,
            offsetUnits: top,
            heightUnits: height,
            contentHeightUnits: contentHeightUnits,
            sheetOrigin: sheet.origin,
            sheetWidth: sheet.width
        )
        onViewportChange?(viewport)
        engine.viewportDidChange(visible: top ... (top + height), viewportHeight: height)
    }
}

// MARK: - UIScrollViewDelegate

extension NotebookHostController: UIScrollViewDelegate {

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isAdjustingGeometry else { return }
        refreshLiveWindow()
        publishViewport()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        engine.recordViewedLocation()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { engine.recordViewedLocation() }
    }

    /// Snaps a flick that was going to land near a page boundary onto that
    /// boundary, so turning a page feels like turning a page.
    ///
    /// Deliberately *not* `isPagingEnabled`. A page is 2304 units tall and the
    /// viewport is nowhere near that on any device, so hard paging would make
    /// the bottom two thirds of every page a place the notebook refuses to
    /// rest — the reader could not stop and read what they had written. So the
    /// snap only applies inside a band around each page top; anywhere else a
    /// scroll is just a scroll, and reading down a long page is untouched.
    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        guard scale > 0 else { return }
        let projectedUnits = targetContentOffset.pointee.y / scale
        let pageCount = max(1, engine.segments.count)
        let nearestTop = NotebookGeometry.nearestPageTop(
            toGlobalY: projectedUnits,
            pageCount: pageCount
        )

        // A quarter of a screen. Wide enough that an ordinary flick toward the
        // next page completes into it, narrow enough that it never takes over
        // a deliberate scroll into the middle of a page.
        let band = viewportHeightUnits() * 0.25
        guard abs(projectedUnits - nearestTop) <= band else { return }

        let maxOffset = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        targetContentOffset.pointee.y = min(max(0, nearestTop * scale), maxOffset)
    }
}

// MARK: - UIGestureRecognizerDelegate

extension NotebookHostController: UIGestureRecognizerDelegate {
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

// MARK: - SegmentCanvasDelegate

extension NotebookHostController: SegmentCanvasDelegate {

    func segmentCanvas(_ canvas: SegmentCanvasView, didBeginWriting segmentID: UUID) {
        lastWrittenSegmentID = segmentID
        engine.writingBegan(inSegment: segmentID)
    }

    func segmentCanvas(
        _ canvas: SegmentCanvasView,
        didEndWriting segmentID: UUID,
        drawing: PKDrawing,
        interactionY: CGFloat?
    ) {
        engine.writingEnded(inSegment: segmentID, drawing: drawing, interactionY: interactionY)
        // Writing near the bottom is the common way to reach the end of the
        // notebook, so extend on the pen lifting as well as on scrolling.
        Task { [weak self] in
            guard let self else { return }
            await self.engine.ensureTrailingRunway()
            self.notebookDidExtend()
        }
    }

    func segmentCanvasDidChange(_ canvas: SegmentCanvasView, segmentID: UUID, drawing: PKDrawing) {
        // Cheap: hold the drawing in memory and mark it dirty. Serialisation
        // is deferred to the autosave pause, so this stays off the ink path.
        // The engine also adds the segment to its lifecycle-flush set here, so
        // backgrounding mid-stroke cannot lose the newest in-memory ink.
        engine.drawingChanged(inSegment: segmentID, drawing: drawing)
    }
}

// MARK: - SegmentTextViewDelegate

extension NotebookHostController: SegmentTextViewDelegate {
    func segmentTextViewDidBeginEditing(_ textView: SegmentTextView, segmentID: UUID) {
        activeTypingSegmentID = segmentID
        if let segment = engine.segment(withID: segmentID) {
            toolState.typingStyle = segment.typedTextStyle
            textView.apply(style: segment.typedTextStyle, inkColor: UIColor(MemoraTokens(appearance).ink))
        }
    }

    func segmentTextViewDidEndEditing(_ textView: SegmentTextView, segmentID: UUID) {
        if activeTypingSegmentID == segmentID { activeTypingSegmentID = nil }
    }

    func segmentTextViewDidChange(
        _ textView: SegmentTextView,
        segmentID: UUID,
        text: String,
        style: TypedTextStyle
    ) {
        engine.typedTextChanged(inSegment: segmentID, text: text, style: style)
        Task { [weak self] in
            guard let self else { return }
            await self.engine.ensureTrailingRunway()
            self.notebookDidExtend()
        }
    }
}

// MARK: - Viewport value

/// The notebook's current presentation geometry, published to SwiftUI so the
/// margin glyphs, the scrollbar and the focus ring can position against real
/// scroll state rather than guessing.
struct NotebookViewport: Equatable {
    var scale: CGFloat = 1
    var offsetUnits: CGFloat = 0
    var heightUnits: CGFloat = 1
    var contentHeightUnits: CGFloat = 1

    /// Where the paper sheet starts inside the notebook screen, in points, and
    /// how wide it is. The margin glyphs and the focus ring are drawn by
    /// SwiftUI in the screen's coordinate space, so they need to know that the
    /// page no longer starts at the window's corner.
    var sheetOrigin: CGPoint = .zero
    var sheetWidth: CGFloat = 0

    /// Converts a global notebook Y into a point in the notebook view.
    func pointY(forGlobalY y: CGFloat) -> CGFloat {
        sheetOrigin.y + (y - offsetUnits) * scale
    }

    var maxScrollUnits: CGFloat { max(0, contentHeightUnits - heightUnits) }

    var progress: Double {
        guard maxScrollUnits > 0 else { return 0 }
        return Double(min(1, max(0, offsetUnits / maxScrollUnits)))
    }

    /// Fraction of the document visible at once — the scrollbar thumb's size.
    var visibleFraction: Double {
        guard contentHeightUnits > 0 else { return 1 }
        return Double(min(1, max(0.02, heightUnits / contentHeightUnits)))
    }
}
