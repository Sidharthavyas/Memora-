//
//  NotePreview.swift
//  Memora
//
//  A view that shows a note's real handwriting on paper.
//
//  Paper — never glass. This is the writing surface, even at thumbnail size.
//

import SwiftUI
import SwiftData

struct NotePreview: View {

    let note: Note
    var cornerRadius: CGFloat = 0

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance
    @Environment(\.notebookStore) private var store

    @State private var image: UIImage?
    @State private var didAttempt = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                tokens.paper

                if note.sourceKind == .typed {
                    RuledPaperPattern()
                    Text(note.recognisedText)
                        .font(.system(size: 15, weight: .regular, design: .default))
                        .foregroundStyle(tokens.ink)
                        .lineSpacing(6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .clipped()
                } else if let image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                        .clipped()
                } else if didAttempt {
                    // Nothing rendered: either a note of pure typed text, or
                    // ink that hasn't loaded yet. A ruled empty page is the
                    // honest representation, not a placeholder graphic.
                    RuledPaperPattern()
                }
            }
            .task(id: previewKey(geo.size)) {
                guard note.sourceKind == .handwriting else {
                    didAttempt = true
                    return
                }
                await load(size: geo.size)
            }
        }
        .background(tokens.paper)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityLabel(note.sourceKind == .typed ? "Typed text preview" : "Handwriting preview")
    }

    private func previewKey(_ size: CGSize) -> String {
        "\(note.id)-\(Int(size.width))x\(Int(size.height))-\(appearance.isDark)-\(note.updatedAt.timeIntervalSince1970)"
    }

    private func load(size: CGSize) async {
        guard size.width > 1, size.height > 1, let location = note.location else {
            didAttempt = true
            return
        }
        let data = await store.loadDrawingData(segmentID: location.segmentID)
        let rendered = await NotePreviewRenderer.shared.preview(
            noteID: note.id,
            revision: Int(note.updatedAt.timeIntervalSince1970),
            location: location,
            drawingData: data,
            size: size,
            isDark: appearance.isDark
        )
        image = rendered
        didAttempt = true
    }
}

/// The ruled lines of the page, for empty previews.
struct RuledPaperPattern: View {
    @Environment(\.tokens) private var tokens

    var body: some View {
        GeometryReader { geo in
            let spacing: CGFloat = 14
            Path { path in
                var y = spacing
                while y < geo.size.height {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: geo.size.width, y: y))
                    y += spacing
                }
            }
            .stroke(tokens.rule, lineWidth: 1)
        }
        .accessibilityHidden(true)
    }
}

