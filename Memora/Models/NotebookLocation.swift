//
//  NotebookLocation.swift
//  Memora
//
//  A stable, restart-proof, expansion-proof address for a place in the notebook.
//
//  What this deliberately is NOT
//  ----------------------------
//  It is not a scroll offset. A scroll offset is meaningless the moment the
//  notebook grows, the window resizes, the device rotates, or the user zooms.
//
//  What it is
//  ----------
//      documentID  — which notebook document
//      segmentID   — which segment, by stable identity (not by index)
//      offsetY     — where inside that segment, in notebook units
//
//  Why segmentID rather than segment index
//  ---------------------------------------
//  Identity survives insertion. If content is ever added *above* a note —
//  today by repair/merge operations, tomorrow by an insert-page feature — an
//  index would silently point at the wrong ink. A UUID cannot. Resolution
//  looks the segment up by ID at read time, computes its current index, and
//  derives the global Y from that. So the same location keeps resolving to the
//  same handwriting no matter how much the document grows above or below it.
//

import Foundation
import CoreGraphics

struct NotebookLocation: Codable, Hashable, Sendable {

    /// Which notebook document this address belongs to.
    let documentID: UUID

    /// Stable identity of the segment. Never an index.
    let segmentID: UUID

    /// Vertical offset inside the segment, in notebook units (0 ..< segmentHeight).
    let offsetY: CGFloat

    /// Horizontal offset inside the segment, in notebook units.
    /// Used for focus framing; not required for correctness.
    var offsetX: CGFloat = 0

    /// Height of the region this location refers to, in notebook units.
    /// Lets "Go to this note" frame the whole note rather than just its top edge.
    var height: CGFloat = 0

    init(
        documentID: UUID,
        segmentID: UUID,
        offsetY: CGFloat,
        offsetX: CGFloat = 0,
        height: CGFloat = 0
    ) {
        self.documentID = documentID
        self.segmentID = segmentID
        self.offsetY = max(0, offsetY)
        self.offsetX = offsetX
        self.height = max(0, height)
    }
}

// MARK: - Resolution

extension NotebookLocation {

    /// Resolves this address to a global Y in notebook units, given the
    /// document's current segment order.
    ///
    /// Returns `nil` if the segment is not part of the supplied order — which
    /// is the honest answer, and lets callers fall back rather than silently
    /// scrolling somewhere wrong.
    func resolveGlobalY(segmentOrder: [UUID]) -> CGFloat? {
        guard let index = segmentOrder.firstIndex(of: segmentID) else { return nil }
        return NotebookGeometry.segmentTop(index: index) + offsetY
    }

    /// The vertical range this location covers, in global notebook units.
    func resolveGlobalRange(segmentOrder: [UUID]) -> ClosedRange<CGFloat>? {
        guard let top = resolveGlobalY(segmentOrder: segmentOrder) else { return nil }
        return top ... (top + max(height, 1))
    }

    /// Builds a location from a global Y, using the document's segment order.
    static func fromGlobalY(
        _ globalY: CGFloat,
        documentID: UUID,
        segmentOrder: [UUID],
        height: CGFloat = 0,
        offsetX: CGFloat = 0
    ) -> NotebookLocation? {
        let split = NotebookGeometry.split(globalY: globalY)
        guard split.index >= 0, split.index < segmentOrder.count else { return nil }
        return NotebookLocation(
            documentID: documentID,
            segmentID: segmentOrder[split.index],
            offsetY: split.y,
            offsetX: offsetX,
            height: height
        )
    }
}

// MARK: - Persistable form
//
// SwiftData stores this as a Codable value on the owning model, so a note's
// address lives and dies with the note and needs no join table.

extension NotebookLocation {
    /// A short, human-readable description used in debug UI and logs.
    /// Contains no note content — safe to log.
    var debugSummary: String {
        "seg \(segmentID.uuidString.prefix(8))… @ y\(Int(offsetY))"
    }
}
