//
//  NotebookGeometry.swift
//  Memora
//
//  The coordinate system of the infinite notebook.
//
//  Why a canonical paper width
//  ---------------------------
//  Ink, note anchors and the last-writing position must survive: rotation,
//  Split View, Slide Over, Stage Manager resizing, a different iPad, an
//  iPhone, and pinch-zoom. If drawing coordinates were in screen points,
//  every one of those events would move the user's handwriting.
//
//  So the notebook has a fixed logical width — `paperWidth` — and the view
//  scales the whole paper to fit whatever width is available. PencilKit
//  therefore always draws into the same coordinate space, and a note anchor
//  recorded on an 11-inch iPad in landscape resolves to exactly the same ink
//  on an iPhone in portrait.
//
//  Why pages
//  ---------
//  Infinity is *not* implemented as one enormous canvas. The notebook is an
//  ordered list of fixed-height pages, each owning its own PKDrawing. Pages
//  are appended as the user approaches the end. Only the pages near the
//  viewport are live PencilKit canvases; the rest are archived ink on disk.
//
//  Those boundaries used to be hidden. The paper was one continuous ruled
//  surface and the canvases were butted edge to edge underneath it, so every
//  2304 units there was a line the reader could not see, could not write
//  across coherently — a stroke that crossed it was stored in the page above,
//  past that page's own height — and which the note segmenter treated as the
//  end of a note. Writing one paragraph over a seam produced two.
//
//  So the seam is now a `pageGutter`: real empty desk between two sheets of
//  paper. There is nothing to write on there, which is exactly the point — a
//  boundary you can see is a boundary that needs no explaining, and a page
//  edge is the most familiar one there is. The canvases clip to their own
//  paper, so ink stops at the edge of the sheet the way it does in life.
//
//  Page height is an exact multiple of the ruled-line height so the ruling
//  starts at the same place on every page.
//

import CoreGraphics

enum NotebookGeometry {

    /// The canonical logical width of the paper, in notebook units.
    /// Chosen to match the approved design's handwriting viewBox width.
    static let paperWidth: CGFloat = 1000

    /// Height of one ruled line, in notebook units.
    ///
    /// The approved design used 57.5 (`paperWidth * 0.0575`). 64 gives
    /// handwriting more room between the lines, which is what makes the page
    /// read as a modern notebook rather than school ruling — and it is what
    /// lets the rules be faint without the writing crowding them.
    static let ruleHeight: CGFloat = 64

    /// Number of ruled lines per segment. 36 × 64 = 2304 units — an exact
    /// multiple, so no seam ever falls mid-rule, and within four units of the
    /// previous 2300 so stored scroll positions land where they used to.
    static let rulesPerSegment: Int = 36

    /// Height of one notebook segment, in notebook units.
    static let segmentHeight: CGFloat = ruleHeight * CGFloat(rulesPerSegment)   // 2304

    /// Vertical offset of the first ruled line.
    /// Approved design: `backgroundPosition = paperWidth * 0.267 - lh`.
    static let ruleOffset: CGFloat = paperWidth * 0.267 - ruleHeight            // 203

    /// Left writing margin, in notebook units (approved: 130 of 1000).
    static let writingMarginLeading: CGFloat = 130

    /// Right writing margin.
    static let writingMarginTrailing: CGFloat = 110

    /// Empty desk between the bottom of one page and the top of the next,
    /// in notebook units — exactly two ruled lines.
    ///
    /// Big enough to read unmistakably as two separate sheets at fit-to-width
    /// on a phone, small enough that scrolling past it is one flick rather
    /// than a journey. Nothing is ever drawn here and no canvas covers it, so
    /// the pen has nothing to write on between pages.
    ///
    /// An exact multiple of `ruleHeight`, like the page height itself, so that
    /// `pageStride` is one too. Anything that lays out ruling against a global
    /// Y — the PDF and PNG exports do — then stays in phase down the whole
    /// notebook instead of drifting by half a line every page.
    static let pageGutter: CGFloat = ruleHeight * 2                      // 128

    /// Distance from one page's top edge to the next page's top edge.
    /// Every global-Y conversion in the notebook goes through this.
    static let pageStride: CGFloat = segmentHeight + pageGutter          // 2432

    /// How many pages the document starts with.
    static let initialSegmentCount: Int = 3

    /// How many segments to append in one extension step.
    static let extensionBatchSize: Int = 2

    /// Extend when the viewport's bottom edge comes within this many notebook
    /// units of the end of the document. One full segment of runway means the
    /// user can never scroll or write into nothing.
    static let extensionTriggerDistance: CGFloat = segmentHeight

    /// Segments kept live as PencilKit canvases on either side of the viewport.
    /// One above and one below is enough to make a stroke that crosses a seam
    /// feel continuous while keeping memory flat during long sessions.
    static let liveSegmentPadding: Int = 1

    /// How far the page is inset from the window edge so it reads as a sheet
    /// sitting on the app's own background rather than as a second app filling
    /// the screen.
    ///
    /// Kept deliberately small. The paper's logical width is fixed at
    /// `paperWidth`, so an inset costs no writing room at all — the same
    /// thousand units of line are there either way — it only renders the page
    /// a couple of percent smaller. A generous margin would have looked more
    /// like a card and less like paper, and would have cost real scale.
    static let sheetInset: CGFloat = 10
    static let sheetInsetNarrow: CGFloat = 8
    static let sheetInsetPhone: CGFloat = 6

    /// Radius of the sheet's top corners. Matches the app's outer glass radius
    /// so the page and the toolbar share one geometry.
    static let sheetCornerRadius: CGFloat = 26

    /// Zoom bounds, expressed as multiples of the fit-to-width scale.
    static let minZoomFactor: CGFloat = 1.0
    static let maxZoomFactor: CGFloat = 3.0

    // MARK: - Conversions

    /// Global Y of the top of the page at `index`, in notebook units.
    static func segmentTop(index: Int) -> CGFloat {
        CGFloat(index) * pageStride
    }

    /// Global Y of the bottom edge of the page at `index` — where its paper
    /// ends and the gutter begins.
    static func segmentBottom(index: Int) -> CGFloat {
        segmentTop(index: index) + segmentHeight
    }

    /// Splits a global notebook Y into (page index, Y within that page).
    ///
    /// A Y that falls in the gutter *below* a page belongs to that page, with
    /// its local Y clamped to the bottom edge of the paper. Every caller of
    /// this is asking "which page is this, and where on it" — and the honest
    /// answer for a point on the desk is the page it just fell off, not the
    /// one it has not reached. The clamp also keeps `segmentTop(index:) +
    /// offsetY` an exact inverse for every offset a `NotebookLocation` can
    /// legally hold.
    static func split(globalY: CGFloat) -> (index: Int, y: CGFloat) {
        let clamped = max(0, globalY)
        let index = Int(clamped / pageStride)
        let local = clamped - CGFloat(index) * pageStride
        return (index, min(local, segmentHeight))
    }

    /// Total content height for a document of `count` pages. The trailing
    /// gutter is trimmed: the notebook ends at the last page's bottom edge,
    /// not at a strip of empty desk below it.
    static func contentHeight(segmentCount: Int) -> CGFloat {
        CGFloat(max(1, segmentCount)) * pageStride - pageGutter
    }

    /// The nearest page top to `globalY`, for snapping a page turn.
    static func nearestPageTop(toGlobalY y: CGFloat, pageCount: Int) -> CGFloat {
        let raw = Int((max(0, y) / pageStride).rounded())
        return segmentTop(index: min(max(0, raw), max(0, pageCount - 1)))
    }
}
