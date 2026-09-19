//
//  DrawingCodec.swift
//  Memora
//
//  PKDrawing ⇄ Data.
//
//  PKDrawing has its own versioned archive format. We store exactly that,
//  untransformed, because it is the user's original handwriting and the one
//  thing in Memora that must survive every future version of the app. We do
//  not re-encode it, simplify it, or store a lossy path approximation.
//
//  Serialisation is comparatively expensive on a large drawing, so it never
//  happens on the main thread during writing — see `NotebookAutosave`.
//

import Foundation
import PencilKit

enum DrawingCodec {

    /// Decodes archived ink. Returns an empty drawing rather than throwing:
    /// a corrupt segment must degrade to blank paper, not to a crash that
    /// takes the whole notebook with it.
    static func decode(_ data: Data?) -> PKDrawing {
        guard let data, !data.isEmpty else { return PKDrawing() }
        do {
            return try PKDrawing(data: data)
        } catch {
            Log.error(Log.notebook, "segment ink failed to decode (\(data.count) bytes); recovering as blank")
            return PKDrawing()
        }
    }

    /// Encodes ink for storage. `nil` for an empty drawing so we don't write
    /// an external-storage blob for every empty segment of runway.
    static func encode(_ drawing: PKDrawing) -> Data? {
        guard !drawing.strokes.isEmpty else { return nil }
        return drawing.dataRepresentation()
    }

    /// Renders a region of a drawing to an image, for note previews and for
    /// handing pixels to Vision. Never called on the main thread.
    static func render(
        _ drawing: PKDrawing,
        rect: CGRect,
        scale: CGFloat
    ) -> UIImage {
        drawing.image(from: rect, scale: scale)
    }

    /// The vertical band a set of strokes occupies, in notebook units.
    static func verticalBounds(of strokes: [PKStroke]) -> ClosedRange<CGFloat>? {
        guard !strokes.isEmpty else { return nil }
        var minY = CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        for stroke in strokes {
            let box = stroke.renderBounds
            minY = min(minY, box.minY)
            maxY = max(maxY, box.maxY)
        }
        guard minY <= maxY else { return nil }
        return minY ... maxY
    }
}
