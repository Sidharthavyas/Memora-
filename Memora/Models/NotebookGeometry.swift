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
//  Why segments
//  ------------
//  Infinity is *not* implemented as one enormous canvas. The notebook is an
//  ordered list of fixed-height segments, each owning its own PKDrawing.
//  Segments are appended as the user approaches the end. Only the segments
//  near the viewport are live PencilKit canvases; the rest are cheap static
//  images or nothing at all.
//
//  Segment height is an exact multiple of the ruled-line height so the rules
//  stay continuous across seams and the notebook never looks segmented.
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

    /// How many segments the document starts with.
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

    /// Global Y of the top of the segment at `index`, in notebook units.
    static func segmentTop(index: Int) -> CGFloat {
        CGFloat(index) * segmentHeight
    }

    /// Splits a global notebook Y into (segment index, Y within that segment).
    static func split(globalY: CGFloat) -> (index: Int, y: CGFloat) {
        let clamped = max(0, globalY)
        let index = Int(clamped / segmentHeight)
        return (index, clamped - CGFloat(index) * segmentHeight)
    }

    /// Total content height for a document of `count` segments.
    static func contentHeight(segmentCount: Int) -> CGFloat {
        CGFloat(max(1, segmentCount)) * segmentHeight
    }
}
