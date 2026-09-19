//
//  NotePreviewRenderer.swift
//  Memora
//
//  Note previews are the user's actual handwriting.
//
//  Every note card, search thumbnail and note hero in the approved design
//  shows handwriting. Those are not decorative illustrations here: each one
//  is a render of the real `PKDrawing` region that the note points at, taken
//  through the note's stable location.
//
//  So a preview is a second, independent proof that the location model works:
//  if the anchor were wrong, the card would show the wrong ink, visibly.
//
//  Rendering happens off the main actor and is cached by note + size, because
//  a Home screen with six cards must not rasterise six drawings on every
//  layout pass.
//

import UIKit
import PencilKit

actor NotePreviewRenderer {

    static let shared = NotePreviewRenderer()

    private struct CacheKey: Hashable {
        let noteID: UUID
        let width: Int
        let height: Int
        let isDark: Bool
        let revision: Int
    }

    private var cache: [CacheKey: UIImage] = [:]
    private let cacheLimit = 64

    /// Renders the ink a note points at, cropped to the note's region and
    /// scaled to fit the requested size.
    func preview(
        noteID: UUID,
        revision: Int,
        location: NotebookLocation,
        drawingData: Data?,
        size: CGSize,
        isDark: Bool
    ) -> UIImage? {
        let key = CacheKey(
            noteID: noteID,
            width: Int(size.width),
            height: Int(size.height),
            isDark: isDark,
            revision: revision
        )
        if let cached = cache[key] { return cached }

        guard let drawingData, !drawingData.isEmpty, size.width > 1, size.height > 1 else { return nil }
        let drawing = DrawingCodec.decode(drawingData)
        guard !drawing.strokes.isEmpty else { return nil }

        // The region the note occupies, in notebook units. Clamped to the
        // drawing's own bounds so a note whose region is taller than its ink
        // still renders tight rather than with a band of empty paper.
        let regionHeight = max(location.height, NotebookGeometry.ruleHeight * 2)
        var region = CGRect(
            x: NotebookGeometry.writingMarginLeading - 24,
            y: location.offsetY,
            width: NotebookGeometry.paperWidth - NotebookGeometry.writingMarginLeading
                - NotebookGeometry.writingMarginTrailing + 48,
            height: regionHeight
        )
        region = region.intersection(drawing.bounds.insetBy(dx: -12, dy: -12))
        guard !region.isNull, region.width > 1, region.height > 1 else { return nil }

        // Match the card's aspect ratio by taking the top of the region — the
        // approved cards show the beginning of a note, sliced, not squashed.
        let targetAspect = size.width / size.height
        let sliceHeight = min(region.height, region.width / max(targetAspect, 0.01))
        let slice = CGRect(x: region.minX, y: region.minY, width: region.width, height: sliceHeight)

        let scale = min(size.width / slice.width, 3)

        // PencilKit inks are appearance-aware. Render under the requested
        // UIKit trait collection instead of applying a blanket color-invert
        // filter in SwiftUI (which would turn blue ink orange, red ink cyan,
        // and generally destroy the user's chosen colors). This mirrors how
        // the live PKCanvasView adapts compatible inks to Dark Mode.
        var rendered: UIImage?
        let traits = UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)
        traits.performAsCurrent {
            rendered = drawing.image(from: slice, scale: max(scale, 0.5))
        }
        guard let image = rendered else { return nil }

        if cache.count >= cacheLimit { cache.removeAll(keepingCapacity: true) }
        cache[key] = image
        return image
    }

    func invalidate(noteID: UUID) {
        cache = cache.filter { $0.key.noteID != noteID }
    }

    func invalidateAll() {
        cache.removeAll()
    }
}
