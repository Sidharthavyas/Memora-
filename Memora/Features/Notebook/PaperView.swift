//
//  PaperView.swift
//  Memora
//
//  The writing surface.
//
//  The paper is the one thing in Memora that is never glass. No blur, no
//  tint, no translucency, no material — just paper and the ruled lines
//  printed on it. This is a hard rule from the approved design and this view
//  is where it is enforced.
//
//  The ruled lines are drawn as a tiled pattern rather than as N line views,
//  because the notebook is unbounded: a view-per-rule would mean an unbounded
//  view count. A one-tile pattern is O(1) memory no matter how far the user
//  writes, and Core Graphics tiles it on the GPU.
//

import UIKit

final class PaperView: UIView {

    private var paperColor: UIColor = .white
    private var ruleColor: UIColor = .black.withAlphaComponent(0.055)
    /// Scale at which the tile was last rendered, so lines stay crisp on zoom.
    private var renderedScale: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        clipsToBounds = true
        layer.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Applies the resolved paper + rule tokens.
    func apply(paper: UIColor, rule: UIColor, zoomScale: CGFloat) {
        let scale = max(1, zoomScale) * (window?.screen.scale ?? UIScreen.main.scale)
        let changed = paper != paperColor || rule != ruleColor || abs(scale - renderedScale) > 0.25
        paperColor = paper
        ruleColor = rule
        guard changed else { return }
        renderedScale = scale
        backgroundColor = UIColor(patternImage: Self.ruleTile(paper: paper, rule: rule, scale: scale))
    }

    /// One tile of ruled paper, exactly `ruleHeight` notebook units tall with
    /// the line positioned so that the first rule of the document lands on
    /// `NotebookGeometry.ruleOffset` — and therefore every rule in every
    /// segment lines up, across every seam, forever.
    /// Internal rather than private so a test can read its pixels. This tile
    /// has already shipped two bugs that were invisible in code review and
    /// obvious in a screenshot.
    static func ruleTile(paper: UIColor, rule: UIColor, scale: CGFloat) -> UIImage {
        let h = NotebookGeometry.ruleHeight
        // The approved design puts the first rule at ruleOffset + (h - 1).
        let firstRule = NotebookGeometry.ruleOffset + h - 1
        let phase = firstRule.truncatingRemainder(dividingBy: h)

        let size = CGSize(width: 8, height: h)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = min(scale, 4)
        format.opaque = true

        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            // Overfill by a unit in every direction.
            //
            // The renderer rounds its pixel canvas *up* from size × scale, so
            // at any fractional scale — which is every zoom level that is not
            // exactly 1× on a 2× screen — the last pixel column and row lie
            // outside `size`. With an opaque format those pixels are left
            // black, and tiling that image printed a black grid across the
            // page: one vertical line every 8 units and a doubled rule.
            //
            // Painting past the edge costs nothing and makes the tile correct
            // at every scale rather than only at the integral ones.
            let bleed = CGRect(x: -1, y: -1, width: size.width + 2, height: size.height + 2)
            paper.setFill()
            ctx.fill(bleed)
            // `.normal`, explicitly.
            //
            // `UIGraphicsImageRendererContext.fill(_:)` composites with the
            // *copy* blend mode: it replaces the destination pixel with the
            // source, alpha and all. A rule painted at 3.5% therefore landed
            // as pure black rather than as a hairline barely darker than the
            // page — which is why the paper has always looked like ruled
            // school stationery instead of the faint guide it is meant to be.
            rule.setFill()
            ctx.fill(
                CGRect(x: -1, y: phase, width: size.width + 2, height: 1),
                blendMode: .normal
            )
        }
    }
}
