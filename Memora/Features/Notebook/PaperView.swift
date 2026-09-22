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
//  because a page is 36 rules tall and there is no reason to spend 36 views
//  on it. A one-tile pattern is O(1) memory and Core Graphics tiles it on the
//  GPU.
//
//  One of these is one *page*. It is sized to a single page and pooled by the
//  scroll host exactly like the canvases are, so what lies between two of them
//  is the desk rather than more paper — which is the whole reason a page
//  boundary is now something the reader can see.
//

import UIKit

final class PaperView: UIView {

    private var paperColor: UIColor = .white
    private var ruleColor: UIColor = .black.withAlphaComponent(0.055)
    /// Scale at which the tile was last rendered, so lines stay crisp on zoom.
    private var renderedScale: CGFloat = 0

    /// Radius of a page's corners, in notebook units. Small: a sheet of paper
    /// is not a card. The container's scale transform applies to this like
    /// everything else, so it stays proportional at every zoom level.
    private static let cornerRadius: CGFloat = 10

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        clipsToBounds = true
        layer.masksToBounds = true
        layer.cornerCurve = .continuous
        layer.cornerRadius = Self.cornerRadius
        // A hairline edge rather than a drop shadow: the pattern needs
        // `masksToBounds`, and a masked layer cannot cast one. In notebook
        // units, so it scales with the page.
        layer.borderWidth = 1
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Applies the resolved paper + rule tokens.
    func apply(paper: UIColor, rule: UIColor, edge: UIColor, zoomScale: CGFloat) {
        layer.borderColor = edge.cgColor
        let scale = max(1, zoomScale) * (window?.screen.scale ?? UIScreen.main.scale)
        let changed = paper != paperColor || rule != ruleColor || abs(scale - renderedScale) > 0.25
        paperColor = paper
        ruleColor = rule
        guard changed else { return }
        renderedScale = scale
        backgroundColor = UIColor(patternImage: Self.ruleTile(paper: paper, rule: rule, scale: scale))
    }

    /// One tile of ruled paper, exactly `ruleHeight` notebook units tall with
    /// the line positioned so that the first rule of a page lands on
    /// `NotebookGeometry.ruleOffset` — and therefore every page carries the
    /// same top margin and the same ruling, forever.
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
