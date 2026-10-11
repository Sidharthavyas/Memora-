//
//  NotebookDiagnosticsView.swift
//  Memora
//
//  The notebook's machinery, drawn on top of the page.
//
//  "It didn't take my writing just there" is close to impossible to act on.
//  The notebook is not one surface — it is a virtualised stack of PencilKit
//  canvases, three live at a time, each pinned to a page and each able to
//  refuse ink for a reason that is invisible: its archived ink is still being
//  read off disk, or no canvas has been placed there at all. The reader
//  experiences a spot that does nothing, and there is nothing on screen to
//  tell them why.
//
//  The page boundary itself is no longer one of those reasons. There is bare
//  desk between two pages now, and it is plainly visible without any overlay —
//  so this draws it as the expected gutter it is rather than as a hole.
//
//  The overlay sits on the controller's own view, at viewport size, and is handed canvas frames already converted into that space — not
//  inside `paperContainer`, which is the whole document and thousands of
//  points tall. A custom-drawn view that large is past what UIKit will back
//  with a bitmap, and the first version of this drew nothing at all for
//  exactly that reason.
//
//  It is a diagnostic and nothing else. It never takes a touch, it is behind a
//  Settings switch that is off by default, and it changes nothing about how
//  the notebook behaves.
//

import UIKit

final class NotebookDiagnosticsView: UIView {

    /// One live canvas, as the overlay needs to describe it.
    struct CanvasState {
        let segmentIndex: Int
        let frame: CGRect
        /// Whether the page's archived ink has been read off disk.
        let isLoaded: Bool
        /// Whether this canvas will currently accept a stroke. When this is
        /// false, the region inside `frame` is exactly the "dead" area.
        let acceptsInput: Bool
    }

    private var states: [CanvasState] = []
    private var totalHeight: CGFloat = 0
    /// Height of the gutter between two pages, in this view's space. A gap of
    /// about this size between two canvases is the page boundary doing its
    /// job, not a region that has lost its canvas.
    private var gutterHeight: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        // The whole point is to sit over the page without ever being in the
        // way of the pen.
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(states: [CanvasState], totalHeight: CGFloat, gutterHeight: CGFloat) {
        self.states = states
        self.totalHeight = totalHeight
        self.gutterHeight = gutterHeight
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.clear(rect)

        let red = UIColor.systemRed
        let green = UIColor.systemGreen
        let amber = UIColor.systemOrange

        for state in states {
            // A region that will not take a stroke is filled, because that is
            // the thing worth seeing from across the room. A healthy one is
            // only outlined.
            let tint: UIColor = state.acceptsInput ? green : red
            if !state.acceptsInput {
                context.setFillColor(tint.withAlphaComponent(0.12).cgColor)
                context.fill(state.frame)
            }
            context.setStrokeColor(tint.withAlphaComponent(0.55).cgColor)
            context.setLineWidth(2)
            context.stroke(state.frame.insetBy(dx: 2, dy: 2))

            // The page's top edge. Drawn because it is useful to see exactly
            // where a canvas begins, not because it is a hazard: a stroke
            // cannot cross it any more.
            context.setStrokeColor(amber.withAlphaComponent(0.8).cgColor)
            context.setLineWidth(2)
            context.setLineDash(phase: 0, lengths: [8, 6])
            context.move(to: CGPoint(x: state.frame.minX, y: state.frame.minY))
            context.addLine(to: CGPoint(x: state.frame.maxX, y: state.frame.minY))
            context.strokePath()
            context.setLineDash(phase: 0, lengths: [])

        }

        // A legend, pinned to the top of the viewport.
        //
        // One page is taller than the screen, so a label drawn at a
        // page's own top edge is usually scrolled off and the reader sees
        // coloured borders with nothing to explain them. Pinning it means the
        // state of every live page is legible without scrolling to find it.
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: UIColor.label
        ]
        // Below the status bar and the notch, not behind them.
        var y: CGFloat = safeAreaInsets.top + 12
        for state in states {
            let label = [
                "page \(state.segmentIndex)",
                state.isLoaded ? "ink loaded" : "ink LOADING",
                state.acceptsInput ? "accepting pen" : "NOT ACCEPTING PEN"
            ].joined(separator: "  ·  ")

            var attributes = attributes
            attributes[.foregroundColor] = state.acceptsInput ? green : red
            let size = (label as NSString).size(withAttributes: attributes)
            let origin = CGPoint(x: 14, y: y)

            context.setFillColor(UIColor.systemBackground.withAlphaComponent(0.92).cgColor)
            context.fill(CGRect(origin: origin, size: size).insetBy(dx: -6, dy: -3))
            (label as NSString).draw(at: origin, withAttributes: attributes)
            y += size.height + 8
        }

        // Anything inside the notebook's scrollable height that no live canvas
        // covers takes no ink at all and has nothing to outline. Saying so is
        // the whole reason this exists.
        guard totalHeight > 0 else { return }
        let covered = states.map(\.frame).sorted { $0.minY < $1.minY }
        var cursor: CGFloat = 0
        var gaps: [CGRect] = []
        for frame in covered {
            if frame.minY > cursor {
                gaps.append(CGRect(x: 0, y: cursor, width: bounds.width, height: frame.minY - cursor))
            }
            cursor = max(cursor, frame.maxY)
        }

        // The gutter between two pages is uncovered on purpose — it is the
        // page boundary, and the reader can already see it. Filling it would
        // paint a warning colour across the one piece of machinery that is
        // now working correctly, on every screen, for ever.
        let tolerance = max(4, gutterHeight * 0.25)
        context.setFillColor(UIColor.systemPurple.withAlphaComponent(0.10).cgColor)
        for gap in gaps where gap.height > 1 && abs(gap.height - gutterHeight) > tolerance {
            context.fill(gap)
        }
    }
}
