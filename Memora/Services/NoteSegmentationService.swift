//
//  NoteSegmentationService.swift
//  Memora
//
//  Turns a page of strokes into notes.
//
//  The user never creates a note. They write, and Memora decides where one
//  piece of writing ends and the next begins — the way you would looking at a
//  page: writing separated by a clear gap of blank paper is two notes;
//  writing on consecutive lines is one.
//
//  This is deliberately geometric rather than semantic. A gap on the page is
//  something the user can see and reason about; a model's opinion about topic
//  boundaries is not, and would make the same handwriting group differently
//  from one day to the next.
//

import Foundation
import PencilKit
import CoreGraphics

struct NoteSegmentationService: Sendable {

    /// A vertical gap of blank paper this large ends a note.
    /// Two and a half ruled lines: bigger than paragraph spacing, smaller than
    /// the gap people leave between separate thoughts.
    var gapThreshold: CGFloat = NotebookGeometry.ruleHeight * 2.5

    /// A contiguous region of writing.
    struct Region: Sendable, Equatable {
        let bounds: CGRect
        let strokeCount: Int
    }

    /// Groups a segment's strokes into regions, top to bottom.
    func regions(in drawing: PKDrawing) -> [Region] {
        let strokes = drawing.strokes
        guard !strokes.isEmpty else { return [] }

        // Sort by the top of each stroke's rendered bounds.
        let boxes = strokes
            .map(\.renderBounds)
            .filter { $0.height.isFinite && $0.width.isFinite }
            .sorted { $0.minY < $1.minY }

        guard !boxes.isEmpty else { return [] }

        var regions: [Region] = []
        var current = boxes[0]
        var count = 1

        for box in boxes.dropFirst() {
            if box.minY - current.maxY > gapThreshold {
                regions.append(Region(bounds: current, strokeCount: count))
                current = box
                count = 1
            } else {
                current = current.union(box)
                count += 1
            }
        }
        regions.append(Region(bounds: current, strokeCount: count))

        // A single stray mark is not a note. Ignoring it keeps the notebook
        // from filling with one-stroke "notes" from doodles and crossings-out.
        return regions.filter { $0.strokeCount > 1 || $0.bounds.height > NotebookGeometry.ruleHeight }
    }
}
