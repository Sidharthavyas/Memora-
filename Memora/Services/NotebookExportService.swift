//
//  NotebookExportService.swift
//  Memora
//
//  Real notebook export. PDF and PNG are rendered from the persisted original
//  PKDrawing data plus the native typed-text layer; text export uses the local
//  OCR/typed content only. No backend or network is involved.
//

import Foundation
import UIKit
import PencilKit

struct NotebookExportService {

    enum ExportError: LocalizedError {
        case emptyNotebook
        case unableToCreateFile

        var errorDescription: String? {
            switch self {
            case .emptyNotebook: return "There is nothing to export yet."
            case .unableToCreateFile: return "Memora couldn't create the export file."
            }
        }
    }

    private static let logicalWidth = NotebookGeometry.paperWidth
    private static let pdfPageSize = CGSize(width: 612, height: 792)
    private static let pageMargin: CGFloat = 24

    static func exportPDF(store: NotebookStore, documentID: UUID) async throws -> URL {
        let segments = await store.loadExportSegments(documentID: documentID)
        guard !segments.isEmpty else { throw ExportError.emptyNotebook }

        let url = try exportURL(extension: "pdf")
        try await Task.detached(priority: .userInitiated) {
            let pageBounds = CGRect(origin: .zero, size: pdfPageSize)
            let printable = pageBounds.insetBy(dx: pageMargin, dy: pageMargin)
            let scale = printable.width / logicalWidth
            let logicalPageHeight = printable.height / scale
            let documentHeight = logicalDocumentHeight(segments)
            let renderer = UIGraphicsPDFRenderer(bounds: pageBounds)

            try renderer.writePDF(to: url) { context in
                var globalY: CGFloat = 0
                while globalY < documentHeight {
                    autoreleasepool {
                        context.beginPage()
                        let cg = context.cgContext
                        cg.saveGState()
                        cg.translateBy(x: printable.minX, y: printable.minY)
                        cg.scaleBy(x: scale, y: scale)
                        cg.clip(to: CGRect(x: 0, y: 0, width: logicalWidth, height: logicalPageHeight))
                        renderDocumentSlice(
                            segments,
                            globalY: globalY,
                            height: logicalPageHeight,
                            in: cg
                        )
                        cg.restoreGState()
                    }
                    globalY += logicalPageHeight
                }
            }
        }.value
        protect(url)
        return url
    }

    static func exportImages(store: NotebookStore, documentID: UUID) async throws -> [URL] {
        let segments = await store.loadExportSegments(documentID: documentID)
        guard !segments.isEmpty else { throw ExportError.emptyNotebook }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Memora-Pages-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        return try await Task.detached(priority: .userInitiated) {
            let imageWidth: CGFloat = 1800
            let scale = imageWidth / logicalWidth
            let logicalPageHeight: CGFloat = 1188
            let imageSize = CGSize(width: imageWidth, height: logicalPageHeight * scale)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let documentHeight = logicalDocumentHeight(segments)
            var urls: [URL] = []
            var pageNumber = 1
            var globalY: CGFloat = 0

            while globalY < documentHeight {
                let currentY = globalY
                let url: URL = try autoreleasepool {
                    let renderer = UIGraphicsImageRenderer(size: imageSize, format: format)
                    let image = renderer.image { ctx in
                        ctx.cgContext.scaleBy(x: scale, y: scale)
                        renderDocumentSlice(
                            segments,
                            globalY: currentY,
                            height: logicalPageHeight,
                            in: ctx.cgContext
                        )
                    }
                    guard let data = image.pngData() else { throw ExportError.unableToCreateFile }
                    let pageURL = directory.appendingPathComponent(
                        String(format: "Memora-%03d.png", pageNumber)
                    )
                    try data.write(to: pageURL, options: .atomic)
                    protect(pageURL)
                    return pageURL
                }
                urls.append(url)
                pageNumber += 1
                globalY += logicalPageHeight
            }
            return urls
        }.value
    }

    static func exportText(store: NotebookStore, documentID: UUID) async throws -> URL {
        let notes = await store.noteSnapshots(documentID: documentID)
        let segments = await store.loadExportSegments(documentID: documentID)
        guard !notes.isEmpty || segments.contains(where: { !$0.typedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw ExportError.emptyNotebook
        }

        var parts: [String] = []
        for note in notes where !note.recognisedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(note.recognisedText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        // Typed-only text may not have been indexed yet if the user exports
        // immediately after typing; include anything not already represented.
        for segment in segments {
            let text = segment.typedText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty, !parts.contains(text) { parts.append(text) }
        }

        let url = try exportURL(extension: "txt")
        try parts.joined(separator: "\n\n").write(to: url, atomically: true, encoding: .utf8)
        protect(url)
        return url
    }

    // MARK: Rendering

    private static func logicalDocumentHeight(_ segments: [NotebookStore.ExportSegmentSnapshot]) -> CGFloat {
        let lastIndex = segments.map(\.index).max() ?? 0
        return NotebookGeometry.segmentTop(index: lastIndex + 1)
    }

    /// Renders one page-sized window in global notebook coordinates. Internal
    /// storage segment boundaries are deliberately invisible here: a PDF/PNG
    /// page may contain the bottom of one segment and the top of the next.
    private static func renderDocumentSlice(
        _ segments: [NotebookStore.ExportSegmentSnapshot],
        globalY: CGFloat,
        height: CGFloat,
        in context: CGContext
    ) {
        let pageRect = CGRect(x: 0, y: 0, width: logicalWidth, height: height)
        // Matches MemoraTokens.paper in light appearance. An export is a
        // picture of the page, so the two are kept in step by hand here
        // because a CGContext has no access to the SwiftUI token set.
        context.setFillColor(UIColor(red: 0.988, green: 0.988, blue: 0.984, alpha: 1).cgColor)
        context.fill(pageRect)
        drawRules(globalY: globalY, height: height, in: context)

        let visibleGlobal = globalY ... (globalY + height)
        for segment in segments {
            let segmentTop = NotebookGeometry.segmentTop(index: segment.index)
            let segmentBottom = segmentTop + NotebookGeometry.segmentHeight
            guard segmentBottom >= visibleGlobal.lowerBound,
                  segmentTop <= visibleGlobal.upperBound else { continue }

            let localVisibleMin = max(0, globalY - segmentTop)
            let localVisibleMax = min(
                NotebookGeometry.segmentHeight,
                globalY + height - segmentTop
            )
            guard localVisibleMax > localVisibleMin else { continue }

            context.saveGState()
            context.translateBy(x: 0, y: segmentTop - globalY)
            renderSegmentContent(
                segment,
                visibleY: localVisibleMin ... localVisibleMax,
                in: context
            )
            context.restoreGState()
        }
    }

    private static func drawRules(globalY: CGFloat, height: CGFloat, in context: CGContext) {
        let h = NotebookGeometry.ruleHeight
        let firstRule = NotebookGeometry.ruleOffset + h - 1
        let phase = firstRule.truncatingRemainder(dividingBy: h)
        var lineGlobalY = phase
        if lineGlobalY < globalY {
            lineGlobalY += ceil((globalY - lineGlobalY) / h) * h
        }

        // Matches MemoraTokens.rule in light appearance.
        context.setStrokeColor(UIColor.black.withAlphaComponent(0.035).cgColor)
        context.setLineWidth(1)
        while lineGlobalY <= globalY + height {
            let y = lineGlobalY - globalY
            context.move(to: CGPoint(x: 0, y: y))
            context.addLine(to: CGPoint(x: logicalWidth, y: y))
            lineGlobalY += h
        }
        context.strokePath()
    }

    private static func renderSegmentContent(
        _ segment: NotebookStore.ExportSegmentSnapshot,
        visibleY: ClosedRange<CGFloat>,
        in context: CGContext
    ) {
        if let data = segment.drawingData,
           let drawing = try? PKDrawing(data: data),
           !drawing.strokes.isEmpty {
            let crop = CGRect(
                x: 0,
                y: visibleY.lowerBound,
                width: logicalWidth,
                height: visibleY.upperBound - visibleY.lowerBound
            )
            if crop.intersects(drawing.bounds.insetBy(dx: -20, dy: -20)) {
                let image = drawing.image(from: crop, scale: 2)
                image.draw(in: crop)
            }
        }

        let typed = segment.typedText
        if !typed.isEmpty {
            let style = segment.typedTextStyle
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = 38
            paragraph.maximumLineHeight = 38
            let attrs: [NSAttributedString.Key: Any] = [
                .font: style.family.font(
                    size: CGFloat(style.size),
                    bold: style.bold,
                    italic: style.italic
                ),
                .foregroundColor: UIColor(red: 0.114, green: 0.114, blue: 0.122, alpha: 1),
                .underlineStyle: style.underline ? NSUnderlineStyle.single.rawValue : 0,
                .paragraphStyle: paragraph
            ]
            NSAttributedString(string: typed, attributes: attrs).draw(
                in: CGRect(
                    x: NotebookGeometry.writingMarginLeading,
                    y: 60,
                    width: logicalWidth - NotebookGeometry.writingMarginLeading
                        - NotebookGeometry.writingMarginTrailing,
                    height: NotebookGeometry.segmentHeight - 180
                )
            )
        }
    }

    private static func exportURL(extension ext: String) throws -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let name = "Memora-\(formatter.string(from: .now)).\(ext)"
        return FileManager.default.temporaryDirectory.appendingPathComponent(name)
    }

    private static func protect(_ url: URL) {
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
    }
}
