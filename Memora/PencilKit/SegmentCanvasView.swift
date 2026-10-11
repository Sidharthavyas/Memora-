//
//  SegmentCanvasView.swift
//  Memora
//
//  One notebook segment's live PencilKit canvas. The view also owns the
//  Shapes modifier: drag a line/rectangle/ellipse/arrow and the result is
//  committed as real PKStrokes, so eraser/lasso/export/persistence all see the
//  same source of truth.
//

import UIKit
import PencilKit

protocol SegmentCanvasDelegate: AnyObject {
    func segmentCanvas(_ canvas: SegmentCanvasView, didBeginWriting segmentID: UUID)
    func segmentCanvas(
        _ canvas: SegmentCanvasView,
        didEndWriting segmentID: UUID,
        drawing: PKDrawing,
        interactionY: CGFloat?
    )
    func segmentCanvasDidChange(_ canvas: SegmentCanvasView, segmentID: UUID, drawing: PKDrawing)
}

final class SegmentCanvasView: PKCanvasView {

    private(set) var segmentID: UUID?
    weak var segmentDelegate: SegmentCanvasDelegate?

    private var isInstallingDrawing = false

    /// PencilKit's own delegate, kept off `self`. See the note on
    /// `SegmentCanvasDelegateProxy` — this is load-bearing, not tidiness.
    private let delegateProxy = SegmentCanvasDelegateProxy()

    private lazy var shapeGesture: UIPanGestureRecognizer = {
        let gesture = UIPanGestureRecognizer(target: self, action: #selector(handleShapeGesture(_:)))
        gesture.maximumNumberOfTouches = 1
        gesture.cancelsTouchesInView = true
        return gesture
    }()
    private let shapePreview = CAShapeLayer()
    private var shapeStart: CGPoint?
    private var shapeKind: NotebookShapeKind = .line
    private var shapeInk = PKInk(.pen, color: .label)
    private var shapeWidth: CGFloat = 3.6
    private var shapeModeEnabled = false
    private var canvasFeedback: UICanvasFeedbackGenerator?

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func configure() {
        backgroundColor = .clear
        isOpaque = false
        isScrollEnabled = false
        bouncesZoom = false
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        // Ink stops at the edge of the sheet.
        //
        // This used to be false, back when the pages were butted edge to edge
        // under one continuous sheet of paper: a stroke dragged past the
        // bottom of a page was stored in that page at a Y greater than the
        // page is tall, and it still *rendered*, so the seam was invisible and
        // writing across it looked like it worked. It did not — the note
        // segmenter saw two notes, and the ink belonged to a page it was not
        // on.
        //
        // Now there is bare desk between one page and the next, and clipping
        // is what makes that mean something: the paper ends where the paper
        // ends. Ink already stored past an edge is carried onto the page below
        // when it loads — see `NotebookEngine.relocateOverflowInk(from:)` —
        // so turning this on loses nothing that was written before it.
        clipsToBounds = true
        layer.masksToBounds = true
        delegateProxy.canvas = self
        delegate = delegateProxy
        drawingPolicy = .default

        // Version 3 is sufficient for the tool set Memora ships and is the
        // first PencilKit content version that preserves Apple Pencil Pro
        // barrel-roll data. Avoid opting new pages into newer PencilKit
        // document formats unless an existing drawing already requires them.
        maximumSupportedContentVersion = .version3

        canvasFeedback = UICanvasFeedbackGenerator(view: self)
        addGestureRecognizer(shapeGesture)
        shapeGesture.isEnabled = false

        shapePreview.fillColor = UIColor.clear.cgColor
        shapePreview.lineCap = .round
        shapePreview.lineJoin = .round
        shapePreview.lineDashPattern = [7, 5]
        shapePreview.isHidden = true
        layer.addSublayer(shapePreview)
    }

    // MARK: - Binding

    func bind(
        segmentID: UUID,
        drawing: PKDrawing,
        tool: PKTool,
        allowsFingerDrawing: Bool,
        shapeKind: NotebookShapeKind,
        shapeInk: PKInk,
        shapeWidth: CGFloat,
        shapeModeEnabled: Bool,
        barrelRollEnabled: Bool
    ) {
        self.segmentID = segmentID
        maximumSupportedContentVersion = supportedContentVersion(
            for: drawing,
            barrelRollEnabled: barrelRollEnabled
        )
        isInstallingDrawing = true
        self.drawing = drawing
        isInstallingDrawing = false
        self.tool = tool
        update(
            tool: tool,
            allowsFingerDrawing: allowsFingerDrawing,
            isRulerActive: isRulerActive,
            shapeKind: shapeKind,
            shapeInk: shapeInk,
            shapeWidth: shapeWidth,
            shapeModeEnabled: shapeModeEnabled,
            barrelRollEnabled: barrelRollEnabled
        )
    }

    func unbind() -> (UUID, PKDrawing)? {
        guard let segmentID else { return nil }
        let result = (segmentID, drawing)
        self.segmentID = nil
        shapeStart = nil
        shapePreview.path = nil
        shapePreview.isHidden = true
        isInstallingDrawing = true
        drawing = PKDrawing()
        isInstallingDrawing = false
        return result
    }

    func update(
        tool: PKTool,
        allowsFingerDrawing: Bool,
        isRulerActive: Bool,
        shapeKind: NotebookShapeKind,
        shapeInk: PKInk,
        shapeWidth: CGFloat,
        shapeModeEnabled: Bool,
        barrelRollEnabled: Bool
    ) {
        self.tool = tool
        drawingPolicy = allowsFingerDrawing ? .anyInput : .pencilOnly
        self.isRulerActive = isRulerActive
        self.shapeKind = shapeKind
        self.shapeInk = shapeInk
        self.shapeWidth = max(1, shapeWidth)
        self.shapeModeEnabled = shapeModeEnabled
        maximumSupportedContentVersion = supportedContentVersion(
            for: drawing,
            barrelRollEnabled: barrelRollEnabled
        )

        drawingGestureRecognizer.isEnabled = !shapeModeEnabled
        shapeGesture.isEnabled = shapeModeEnabled
        // A trackpad click-drag arrives as an indirect pointer on iPadOS and
        // as a direct touch in the Simulator, so a canvas open to non-Pencil
        // input has to accept both or the Shapes tool would be the one tool a
        // trackpad could not use.
        shapeGesture.allowedTouchTypes = allowsFingerDrawing
            ? [
                NSNumber(value: UITouch.TouchType.direct.rawValue),
                NSNumber(value: UITouch.TouchType.indirectPointer.rawValue),
                NSNumber(value: UITouch.TouchType.pencil.rawValue)
              ]
            : [NSNumber(value: UITouch.TouchType.pencil.rawValue)]

        shapePreview.strokeColor = shapeInk.color.cgColor
        shapePreview.lineWidth = max(1, shapeWidth)
        if !shapeModeEnabled {
            shapePreview.isHidden = true
            shapePreview.path = nil
            shapeStart = nil
        }
    }


    /// Keeps new drawings on the smallest PencilKit content format that fully
    /// supports Memora's current tool set. If a drawing already contains a
    /// future PencilKit format, never lower its ceiling and risk making it
    /// uneditable after a settings change or app upgrade.
    private func supportedContentVersion(
        for drawing: PKDrawing,
        barrelRollEnabled: Bool
    ) -> PKContentVersion {
        let required = drawing.requiredContentVersion
        if required.rawValue > PKContentVersion.version3.rawValue {
            return .latest
        }
        if barrelRollEnabled || required.rawValue >= PKContentVersion.version3.rawValue {
            return .version3
        }
        return .version2
    }

    func updateRenderScale(zoomScale: CGFloat) {
        let target = min(max(1, zoomScale) * (window?.screen.scale ?? UIScreen.main.scale), 6)
        guard abs(contentScaleFactor - target) > 0.2 else { return }
        contentScaleFactor = target
        layer.contentsScale = target
        shapePreview.contentsScale = target
        setNeedsDisplay()
    }

    // MARK: - Shapes

    @objc private func handleShapeGesture(_ gesture: UIPanGestureRecognizer) {
        guard shapeModeEnabled, let segmentID else { return }
        let point = gesture.location(in: self)

        switch gesture.state {
        case .began:
            canvasFeedback?.prepare()
            shapeStart = point
            shapePreview.isHidden = false
            segmentDelegate?.segmentCanvas(self, didBeginWriting: segmentID)

        case .changed:
            guard let start = shapeStart else { return }
            shapePreview.path = previewPath(from: start, to: point).cgPath

        case .ended:
            guard let start = shapeStart else { return }
            let strokes = strokesForShape(from: start, to: point)
            if !strokes.isEmpty {
                let oldDrawing = drawing
                let newDrawing = drawing.appending(PKDrawing(strokes: strokes))
                undoManager?.registerUndo(withTarget: self) { target in
                    target.replaceDrawingFromUndo(oldDrawing)
                }
                isInstallingDrawing = true
                drawing = newDrawing
                isInstallingDrawing = false
                segmentDelegate?.segmentCanvasDidChange(self, segmentID: segmentID, drawing: newDrawing)
                segmentDelegate?.segmentCanvas(
                    self,
                    didEndWriting: segmentID,
                    drawing: newDrawing,
                    interactionY: point.y
                )
                canvasFeedback?.pathCompleted(at: point)
            } else {
                segmentDelegate?.segmentCanvas(
                    self,
                    didEndWriting: segmentID,
                    drawing: drawing,
                    interactionY: point.y
                )
            }
            finishShapePreview()

        case .cancelled, .failed:
            segmentDelegate?.segmentCanvas(
                self,
                didEndWriting: segmentID,
                drawing: drawing,
                interactionY: nil
            )
            finishShapePreview()

        default:
            break
        }
    }

    private func replaceDrawingFromUndo(_ replacement: PKDrawing) {
        let current = drawing
        undoManager?.registerUndo(withTarget: self) { target in
            target.replaceDrawingFromUndo(current)
        }
        isInstallingDrawing = true
        drawing = replacement
        isInstallingDrawing = false
        if let segmentID {
            segmentDelegate?.segmentCanvasDidChange(self, segmentID: segmentID, drawing: replacement)
        }
    }

    private func finishShapePreview() {
        shapeStart = nil
        shapePreview.path = nil
        shapePreview.isHidden = true
    }

    private func previewPath(from start: CGPoint, to end: CGPoint) -> UIBezierPath {
        let path = UIBezierPath()
        switch shapeKind {
        case .line:
            path.move(to: start)
            path.addLine(to: end)
        case .rectangle:
            path.append(UIBezierPath(rect: normalizedRect(from: start, to: end)))
        case .ellipse:
            path.append(UIBezierPath(ovalIn: normalizedRect(from: start, to: end)))
        case .arrow:
            path.move(to: start)
            path.addLine(to: end)
            let heads = arrowHeadPoints(from: start, to: end)
            path.move(to: end)
            path.addLine(to: heads.0)
            path.move(to: end)
            path.addLine(to: heads.1)
        }
        return path
    }

    private func strokesForShape(from start: CGPoint, to end: CGPoint) -> [PKStroke] {
        guard hypot(end.x - start.x, end.y - start.y) >= 3 else { return [] }
        switch shapeKind {
        case .line:
            return [stroke(points: sampledLine(from: start, to: end))]
        case .rectangle:
            let r = normalizedRect(from: start, to: end)
            let a = CGPoint(x: r.minX, y: r.minY)
            let b = CGPoint(x: r.maxX, y: r.minY)
            let c = CGPoint(x: r.maxX, y: r.maxY)
            let d = CGPoint(x: r.minX, y: r.maxY)
            return [
                stroke(points: sampledLine(from: a, to: b)),
                stroke(points: sampledLine(from: b, to: c)),
                stroke(points: sampledLine(from: c, to: d)),
                stroke(points: sampledLine(from: d, to: a))
            ]
        case .ellipse:
            let r = normalizedRect(from: start, to: end)
            let center = CGPoint(x: r.midX, y: r.midY)
            let rx = r.width / 2
            let ry = r.height / 2
            let points = (0...48).map { i -> CGPoint in
                let a = CGFloat(i) / 48 * 2 * .pi
                return CGPoint(x: center.x + cos(a) * rx, y: center.y + sin(a) * ry)
            }
            return [stroke(points: points)]
        case .arrow:
            let heads = arrowHeadPoints(from: start, to: end)
            return [
                stroke(points: sampledLine(from: start, to: end)),
                stroke(points: sampledLine(from: end, to: heads.0)),
                stroke(points: sampledLine(from: end, to: heads.1))
            ]
        }
    }

    private func stroke(points: [CGPoint]) -> PKStroke {
        let controlPoints = points.enumerated().map { index, point in
            PKStrokePoint(
                location: point,
                timeOffset: Double(index) * 0.008,
                size: CGSize(width: shapeWidth, height: shapeWidth),
                opacity: 1,
                force: 1,
                azimuth: 0,
                altitude: .pi / 2
            )
        }
        let path = PKStrokePath(controlPoints: controlPoints, creationDate: .now)
        return PKStroke(ink: shapeInk, path: path)
    }

    private func sampledLine(from start: CGPoint, to end: CGPoint, samples: Int = 12) -> [CGPoint] {
        (0...samples).map { i in
            let t = CGFloat(i) / CGFloat(samples)
            return CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
        }
    }

    private func normalizedRect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    private func arrowHeadPoints(from start: CGPoint, to end: CGPoint) -> (CGPoint, CGPoint) {
        let angle = atan2(end.y - start.y, end.x - start.x)
        let length = max(14, min(34, hypot(end.x - start.x, end.y - start.y) * 0.18))
        let wing: CGFloat = .pi / 7
        return (
            CGPoint(x: end.x - cos(angle - wing) * length, y: end.y - sin(angle - wing) * length),
            CGPoint(x: end.x - cos(angle + wing) * length, y: end.y - sin(angle + wing) * length)
        )
    }
}

// MARK: - PencilKit callbacks

extension SegmentCanvasView {

    fileprivate func canvasDidBeginUsingTool() {
        guard !shapeModeEnabled, let segmentID else { return }
        segmentDelegate?.segmentCanvas(self, didBeginWriting: segmentID)
    }

    fileprivate func canvasDidEndUsingTool() {
        guard !shapeModeEnabled, let segmentID else { return }
        let point = drawingGestureRecognizer.location(in: self)
        let interactionY = point.y.isFinite ? point.y : nil
        segmentDelegate?.segmentCanvas(
            self,
            didEndWriting: segmentID,
            drawing: drawing,
            interactionY: interactionY
        )
    }

    fileprivate func canvasDrawingDidChange() {
        guard !isInstallingDrawing, !shapeModeEnabled, let segmentID else { return }
        segmentDelegate?.segmentCanvasDidChange(self, segmentID: segmentID, drawing: drawing)
    }
}

// MARK: - Delegate proxy
//
// `PKCanvasView` implements the private drawing hooks it then forwards to its
// own `delegate`. A `PKCanvasView` subclass that appoints *itself* as that
// delegate therefore hands each hook straight back to PencilKit's own
// implementation of it, and `_canvasViewWillBeginDrawing:` recurses until the
// main thread is gone — which looks, from the outside, exactly like the
// notebook freezing the instant it opens.
//
// It stayed dormant for as long as nothing could begin drawing: with
// "only Apple Pencil draws" on a machine with no Pencil, PencilKit never
// entered that path. Opening the canvas to a trackpad is what made a latent
// cycle a hang, so the delegate has to live somewhere other than the canvas.
//
// Ownership runs one way only: the canvas owns the proxy (because
// `PKCanvasView.delegate` is weak) and the proxy refers back weakly.

private final class SegmentCanvasDelegateProxy: NSObject, PKCanvasViewDelegate {

    weak var canvas: SegmentCanvasView?

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        canvas?.canvasDidBeginUsingTool()
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        canvas?.canvasDidEndUsingTool()
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        canvas?.canvasDrawingDidChange()
    }
}
