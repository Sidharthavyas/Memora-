//
//  NotebookView.swift
//  Memora
//
//  The Notebook screen: paper, ink, margin glyphs, toolbar, scrollbar.
//
//  Everything translucent floats *around* the page and never on top of the
//  writing. The paper occupies the whole screen; the glass occupies the edges.
//

import SwiftUI
import PencilKit

struct NotebookView: View {

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance
    @Environment(\.notebookEngine) private var engine
    @Environment(\.toolState) private var toolState
    @Environment(\.appSettings) private var settings
    @Environment(\.toastCenter) private var toast

    @State private var viewport = NotebookViewport()
    @State private var activeMarker: MarginMarker?
    @State private var canUndo = false
    @State private var canRedo = false
    @State private var hostBridge = NotebookHostBridge()

    private var visibleMarkers: [MarginMarker] {
        guard settings.recogniseHandwriting else { return [] }
        if settings.suggestCalendarEvents { return engine.markers }
        return engine.markers.filter { $0.kind != .event && $0.kind != .meeting }
    }

    var body: some View {
        ZStack {
            // The writing surface. Fills everything; never covered.
            NotebookCanvasHost(
                engine: engine,
                toolState: toolState,
                typingStyle: toolState.typingStyle,
                showsDiagnostics: settings.showsNotebookDiagnostics && AppConfig.current.showsDebugTools,
                pendingJump: engine.pendingJump,
                settings: settings,
                appearance: appearance,
                bridge: hostBridge,
                onViewportChange: { viewport = $0 },
                onUndoStateChange: { canUndo = $0; canRedo = $1 }
            )
            .ignoresSafeArea()

            pencilHoverPreview

            // Margin glyphs, positioned against real scroll state.
            marginMarkers

            // Focus ring after "Go to this note".
            focusRing

            // The approved custom scrollbar, driving the real notebook.
            HStack {
                Spacer()
                NotebookScrollbar(
                    viewport: viewport,
                    onScrub: { engine.scrub(toProgress: $0) },
                    onPage: { pages in
                        let target = viewport.offsetUnits + viewport.heightUnits * CGFloat(pages)
                        let progress = viewport.maxScrollUnits > 0
                            ? Double(target / viewport.maxScrollUnits) : 0
                        engine.scrub(toProgress: progress)
                    }
                )
            }

            // Immersive toggle.
            VStack {
                HStack {
                    Spacer()
                    immersiveButton
                }
                Spacer()
            }
            .padding(.trailing, 18)
            .padding(.top, appearance.density == .phone ? 60 : 44)

            // Which page this is, and the way to the next one. Sits directly
            // above the writing toolbar, in the same glass language.
            VStack {
                Spacer()
                NotebookPageRail(
                    context: engine.pageContext,
                    isHidden: toolState.isChromeHidden,
                    onPrevious: { engine.goToPreviousPage() },
                    onNext: { engine.goToNextPage() }
                )
                .padding(.bottom, railBottomPadding)
            }

            // Context controls live just above the page rail and use the same
            // glass language as the approved prototype.
            VStack {
                Spacer()
                if toolState.isTypingMode {
                    TypingFormatBar(toolState: toolState)
                        .padding(.bottom, contextBarBottomPadding)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else if toolState.tool == .shapes {
                    ShapePalette(toolState: toolState)
                        .padding(.bottom, contextBarBottomPadding)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .animation(MemoraMotion.spring(appearance), value: toolState.isTypingMode)
            .animation(MemoraMotion.spring(appearance), value: toolState.tool)

            // The floating toolbar.
            VStack {
                Spacer()
                NotebookToolbar(
                    toolState: toolState,
                    canUndo: canUndo,
                    canRedo: canRedo,
                    onUndo: { hostBridge.undo?() },
                    onRedo: { hostBridge.redo?() }
                )
                .padding(.bottom, appearance.density == .phone ? 88 : 20)
            }
        }
        .background(tokens.paper.ignoresSafeArea())
        .sheet(item: $activeMarker) { marker in
            if marker.kind == .manual, let noteID = marker.noteID {
                // Nothing was detected here, so there is no detection to show
                // options for — only the reader's own words, and the question
                // of what to do with them.
                AddTaskSheet(
                    noteID: noteID,
                    initialText: marker.title,
                    markerID: marker.id
                )
            } else {
                DetectionSheet(marker: marker)
            }
        }
        .onChange(of: engine.isWriting) { _, writing in
            // The interface gets out of the way while the pen is down and
            // comes back a beat after it lifts.
            if writing {
                guard !toolState.isImmersive else { return }
                withAnimation(MemoraMotion.spring(appearance)) { toolState.isChromeHidden = true }
            } else {
                Task {
                    try? await Task.sleep(for: .seconds(1.1))
                    guard !engine.isWriting else { return }
                    withAnimation(MemoraMotion.spring(appearance)) { toolState.isChromeHidden = false }
                }
            }
        }
        .task {
            toolState.pencilOnlyDrawing = settings.onlyPencilDraws
            toolState.trackpadWriting = settings.trackpadWriting
            await engine.refreshMarkers()
        }
        .onChange(of: settings.onlyPencilDraws) { _, value in
            toolState.pencilOnlyDrawing = value
        }
        .onChange(of: settings.trackpadWriting) { _, value in
            toolState.trackpadWriting = value
        }
    }

    // MARK: - Bottom stack metrics
    //
    // Three bars can share the bottom edge: the toolbar, the page rail above
    // it, and a context bar above that. They are separate ZStack layers rather
    // than one VStack because the toolbar's position is transcribed from the
    // approved design and must not move when the others appear — so each one
    // measures up from the bottom instead.

    /// Just above the writing toolbar.
    private var railBottomPadding: CGFloat {
        appearance.density == .phone ? 148 : 82
    }

    /// Above the page rail, which is itself above the toolbar.
    private var contextBarBottomPadding: CGFloat {
        railBottomPadding + (appearance.density == .regular ? 56 : 52)
    }

    // MARK: - Pencil hover

    @ViewBuilder
    private var pencilHoverPreview: some View {
        if let point = hostBridge.hoverPoint, !toolState.isTypingMode {
            let resolver = ToolResolver(
                tool: toolState.tool.isInking ? toolState.tool : .pen,
                colorIndex: toolState.colorIndex,
                size: toolState.size,
                isDark: appearance.isDark
            )
            let diameter = min(44, max(8, resolver.resolvedWidth * max(viewport.scale, 0.5)))
            Circle()
                .stroke(tokens.ink.opacity(0.62), lineWidth: 1.25)
                .frame(width: diameter, height: max(5, diameter * 0.7))
                .rotationEffect(.radians(toolState.nibAngle))
                .position(point)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    // MARK: - Margin glyphs
    //
    // The approved "invisible AI" affordance: a small contextual chip in the
    // margin beside recognised handwriting. No popup, no interruption, no
    // announcement. Tap it only if you want it.

    private var marginMarkers: some View {
        GeometryReader { geo in
            ForEach(placedMarkers(inViewportHeight: geo.size.height)) { placed in
                MarginMarkerChip(marker: placed.marker) {
                    activeMarker = placed.marker
                } onSwipeAway: {
                    let marker = placed.marker
                    Task {
                        let message = await engine.swipeAway(marker)
                        toast.show(message)
                    }
                }
                .position(x: markerX(in: geo.size.width), y: placed.y)
                .transition(.opacity.combined(with: .offset(x: -10)))
            }
        }
        .allowsHitTesting(true)
        .animation(MemoraMotion.spring(appearance), value: engine.markers.map(\.id))
    }

    /// A glyph, resolved to where it is actually drawn.
    private struct PlacedMarker: Identifiable {
        let marker: MarginMarker
        let y: CGFloat
        var id: UUID { marker.id }
    }

    /// One note region can hold several things worth a glyph — a task and the
    /// date it happens on, two dates on consecutive lines — and they all
    /// resolve to the same anchor, because the anchor is the *region*, not the
    /// line. Stack them down the margin rather than drawing them on top of one
    /// another, which would leave the reader tapping a chip they cannot see.
    private func placedMarkers(inViewportHeight height: CGFloat) -> [PlacedMarker] {
        let spacing: CGFloat = 34
        var placed: [PlacedMarker] = []
        var previousY = -CGFloat.greatestFiniteMagnitude

        for marker in visibleMarkers {
            let y = viewport.pointY(forGlobalY: marker.globalY)
            guard y > -40, y < height + 40 else { continue }
            let stacked = max(y, previousY + spacing)
            let clamped = max(40, min(max(40, height - 40), stacked))
            previousY = clamped
            placed.append(PlacedMarker(marker: marker, y: clamped))
        }
        return placed
    }

    private func markerX(in width: CGFloat) -> CGFloat {
        // Sits in the left margin of the page, as in the approved design —
        // measured from the sheet's edge, not the window's.
        viewport.sheetOrigin.x + (appearance.density == .regular ? 74 : 58)
    }

    // MARK: - Focus ring

    @ViewBuilder
    private var focusRing: some View {
        if let range = engine.focusedNoteRange {
            GeometryReader { geo in
                let top = viewport.pointY(forGlobalY: range.lowerBound)
                let height = (range.upperBound - range.lowerBound) * viewport.scale
                let sheetWidth = viewport.sheetWidth > 0 ? viewport.sheetWidth : geo.size.width
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(tokens.blue.opacity(0.5), lineWidth: 2)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(tokens.blue.opacity(0.06))
                    )
                    .frame(width: max(44, sheetWidth - 96), height: max(44, height) + 20)
                    .position(x: viewport.sheetOrigin.x + sheetWidth / 2, y: top + height / 2)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            .animation(MemoraMotion.transition(appearance), value: engine.focusedNoteRange)
        }
    }

    // MARK: - Immersive

    private var immersiveButton: some View {
        Button {
            withAnimation(MemoraMotion.spring(appearance)) {
                toolState.isImmersive.toggle()
            }
            toast.show(toolState.isImmersive ? "Writing mode · interface hidden" : "Interface restored")
        } label: {
            Glyph(.expand, size: 20)
                .frame(width: 44, height: 44)
                .foregroundStyle(tokens.ink2)
                .glassSurface(.g1, cornerRadius: 16, interactive: true)
        }
        .buttonStyle(ToolButtonStyle())
        .opacity(toolState.isImmersive ? 0.55 : 1)
        .accessibilityLabel(toolState.isImmersive ? "Show interface" : "Hide interface while writing")
    }
}

// MARK: - Margin chip

struct MarginMarkerChip: View {
    let marker: MarginMarker
    let action: () -> Void
    /// Swiped left: the chip goes, and what it pointed at is kept in Tasks.
    var onSwipeAway: (() -> Void)? = nil

    @Environment(\.tokens) private var tokens
    @State private var dragX: CGFloat = 0

    /// Far enough left that it was meant, short of a stray graze.
    private let swipeThreshold: CGFloat = 44

    var body: some View {
        chip
            .offset(x: min(0, dragX))
            .opacity(1 - Double(min(1, max(0, -dragX) / 120)) * 0.6)
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        // Only a leftward, mostly horizontal drag moves the chip.
                        guard abs(value.translation.width) > abs(value.translation.height) else { return }
                        dragX = value.translation.width
                    }
                    .onEnded { value in
                        if value.translation.width < -swipeThreshold,
                           abs(value.translation.width) > abs(value.translation.height),
                           let onSwipeAway {
                            withAnimation(.easeOut(duration: 0.18)) { dragX = -160 }
                            Haptics.shared.selectionChanged()
                            onSwipeAway()
                        } else {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { dragX = 0 }
                        }
                    }
            )
            .accessibilityAction(named: Text(marker.kind == .manual ? "Add to Tasks and hide" : "Keep in Tasks and hide")) {
                onSwipeAway?()
            }
    }

    private var chip: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Circle()
                    .fill(isQuiet ? tokens.ink3 : tokens.blue)
                    .frame(width: 6, height: 6)
                Text(marker.kind.label)
                    .font(MemoraFont.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(isQuiet ? tokens.ink2 : tokens.blue)
            }
            .padding(.leading, 8)
            .padding(.trailing, 11)
            .padding(.vertical, 5)
            .glassCapsule(.g2, interactive: true)
        }
        .buttonStyle(ToolButtonStyle())
        .accessibilityLabel(isQuiet && marker.kind == .manual
                            ? "Add as task: \(marker.title)"
                            : "\(marker.kind.label) detected: \(marker.title)")
        .accessibilityHint(marker.kind == .manual
                           ? "Turn this writing into a task, reminder or calendar event"
                           : "Opens options for this detection")
    }

    /// Memora found something, versus Memora offering to be told. The second
    /// is not a claim about the page and should not carry a claim's colour.
    private var isQuiet: Bool {
        marker.kind == .unrecognised || marker.kind == .manual
    }
}

// MARK: - Bridge

/// Lets the SwiftUI toolbar reach imperative actions on the UIKit host
/// (undo/redo live in PencilKit's undo manager, not in our own state).
@MainActor
@Observable
final class NotebookHostBridge {
    var undo: (() -> Void)?
    var redo: (() -> Void)?
    var hoverPoint: CGPoint?
    var hoverAltitude: CGFloat = .pi / 2
    var hoverRoll: CGFloat = 0
}

// MARK: - UIViewControllerRepresentable

struct NotebookCanvasHost: UIViewControllerRepresentable {

    let engine: NotebookEngine
    let toolState: NotebookToolState
    /// Passed as a *value*, and deliberately so — do not remove it as unused.
    ///
    /// `toolState` above is only a reference, and under Observation holding a
    /// reference registers no dependency on its properties: a view is
    /// invalidated by the properties its body actually reads. `NotebookView`
    /// happens to read `tool`, `colorIndex`, `size` and `isTypingMode` for the
    /// nib cursor, which is the only reason changing those reached the
    /// controller at all — while `typingStyle` was read nowhere, so toggling
    /// bold, italic or underline never re-ran `updateUIViewController` and
    /// never reached the text view.
    ///
    /// Reading it at the call site establishes that dependency, and being
    /// `Hashable` lets SwiftUI diff it.
    let typingStyle: TypedTextStyle

    /// Passed as a value for exactly the reason `typingStyle` above is.
    ///
    /// It lives on `settings`, which is only a reference here, and no part of
    /// `NotebookView`'s body reads this particular property — so flipping the
    /// switch in Settings registered no dependency, never invalidated this
    /// view, never re-ran `updateUIViewController`, and the overlay simply
    /// never appeared. The same trap, one property along.
    let showsDiagnostics: Bool

    /// Passed as a value for exactly the reason the two above are — and this
    /// one is what makes every jump in the app arrive at all.
    ///
    /// `updateUIViewController` below is where a pending jump is consumed, but
    /// it is not `body`, so reading `engine.pendingJump` there registers no
    /// dependency on it. Asking the engine to jump therefore invalidated
    /// nothing, and the request sat in `pendingJump` until something else
    /// happened to re-run this view — a tab switch, a scroll, a tool change.
    /// Which is why jumps arriving *with* a navigation always looked fine, and
    /// the page rail's own arrows, which change nothing else on screen, did
    /// nothing at all.
    ///
    /// Reading it here, in `body`, is what ties the two together.
    let pendingJump: NotebookJump?

    let settings: AppSettings
    let appearance: MemoraAppearance
    let bridge: NotebookHostBridge
    let onViewportChange: (NotebookViewport) -> Void
    let onUndoStateChange: (Bool, Bool) -> Void

    func makeUIViewController(context: Context) -> NotebookHostController {
        let controller = NotebookHostController(
            engine: engine,
            toolState: toolState,
            settings: settings,
            appearance: appearance
        )
        controller.onViewportChange = { viewport in
            onViewportChange(viewport)
            onUndoStateChange(controller.canUndo, controller.canRedo)
        }
        controller.onPencilHover = { point, altitude, roll in
            bridge.hoverPoint = point
            bridge.hoverAltitude = altitude
            bridge.hoverRoll = roll
        }
        bridge.undo = { [weak controller] in
            controller?.performUndo()
            onUndoStateChange(controller?.canUndo ?? false, controller?.canRedo ?? false)
        }
        bridge.redo = { [weak controller] in
            controller?.performRedo()
            onUndoStateChange(controller?.canUndo ?? false, controller?.canRedo ?? false)
        }
        return controller
    }

    func updateUIViewController(_ controller: NotebookHostController, context: Context) {
        controller.update(toolState: toolState, settings: settings, appearance: appearance)

        // Segment count changed — the notebook grew.
        controller.notebookDidExtend()

        // A jump was requested by Home, Search, Timeline, Calendar or the scrollbar.
        if let jump = engine.consumeJump() {
            controller.performJump(jump)
        }
    }
}
