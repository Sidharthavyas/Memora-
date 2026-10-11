//
//  NotebookDocument.swift
//  Memora
//
//  The notebook itself: an ordered, indefinitely extensible list of segments.
//
//  There is exactly one notebook in Memora 1.0 — "no folders, no files to
//  name" — but the model is a document rather than a singleton so that
//  multiple notebooks, or an imported notebook, need no migration later.
//

import Foundation
import SwiftData
import CoreGraphics

@Model
final class NotebookDocument {

    var id: UUID = UUID()

    var title: String = "Notebook"
    var createdAt: Date = Date.now
    var updatedAt: Date = Date.now

    /// Segments, in document order. Order is authoritative via `index`, not
    /// via array position, because SwiftData does not guarantee ordering.
    @Relationship(deleteRule: .cascade, inverse: \NotebookSegment.document)
    var segments: [NotebookSegment]? = []

    // MARK: Continue Writing
    //
    // Persisted so "Continue writing" restores the actual place the user
    // stopped — across backgrounding, termination and cold launch.

    private var lastWritingLocationData: Data?

    /// The last place the user actually put ink on the page.
    var lastWritingLocation: NotebookLocation? {
        get {
            guard let lastWritingLocationData else { return nil }
            return try? JSONDecoder().decode(NotebookLocation.self, from: lastWritingLocationData)
        }
        set { lastWritingLocationData = newValue.flatMap { try? JSONEncoder().encode($0) } }
    }

    /// When that happened, for the "2 minutes ago" line on the Home CTA.
    var lastWritingAt: Date?

    /// The last place the user was *looking*, which is not always where they
    /// last wrote. Restored when the Notebook tab is opened normally, so
    /// reopening the notebook feels like picking a book back up.
    private var lastViewedLocationData: Data?

    var lastViewedLocation: NotebookLocation? {
        get {
            guard let lastViewedLocationData else { return nil }
            return try? JSONDecoder().decode(NotebookLocation.self, from: lastViewedLocationData)
        }
        set { lastViewedLocationData = newValue.flatMap { try? JSONEncoder().encode($0) } }
    }

    init(
        id: UUID = UUID(),
        title: String = "Notebook",
        createdAt: Date = .now,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

extension NotebookDocument {

    /// Segments in true document order.
    var orderedSegments: [NotebookSegment] {
        (segments ?? []).sorted { $0.index < $1.index }
    }

    /// The segment order used to resolve every `NotebookLocation`.
    var segmentOrder: [UUID] {
        orderedSegments.map(\.id)
    }

    /// Current total height of the notebook, in notebook units.
    var contentHeight: CGFloat {
        NotebookGeometry.contentHeight(segmentCount: max(segments?.count ?? 0, 1))
    }

    /// Display page number for a global Y. Purely cosmetic: the approved design
    /// shows "Page 148" and users like a number, but nothing depends on it.
    func displayPage(forGlobalY y: CGFloat) -> Int {
        NotebookGeometry.split(globalY: y).index + 1
    }
}

@Model
final class NotebookSegment {

    /// Stable identity. Every `NotebookLocation` points at one of these.
    var id: UUID = UUID()

    /// Position in the document. Segments are appended, so this normally only
    /// ever grows — but it is a stored field, not an array index, so inserting
    /// is possible without invalidating a single note address.
    var index: Int = 0

    /// The user's handwriting for this segment, as an archived `PKDrawing`.
    ///
    /// This is the source of truth for everything Memora knows. It is written
    /// by PencilKit and read by PencilKit; recognition and intelligence only
    /// ever read a rendered copy of it.
    ///
    /// Stored externally so a long writing session doesn't bloat the store
    /// file and so loading a segment's metadata doesn't drag megabytes of ink
    /// into memory with it.
    @Attribute(.externalStorage) var drawingData: Data?

    /// Typed text laid over the paper, for the keyboard-typing mode in the
    /// approved toolbar. Kept separate from ink: typing is not handwriting.
    var typedText: String = ""

    // MARK: Typed text formatting
    // Primitive storage keeps this model migration-friendly and lets the
    // typing overlay reproduce the approved font/size/emphasis controls.
    var typedFontFamilyRaw: String = TypedTextStyle.default.family.rawValue
    var typedFontSize: Double = TypedTextStyle.default.size
    var typedBold: Bool = false
    var typedItalic: Bool = false
    var typedUnderline: Bool = false

    var typedTextStyle: TypedTextStyle {
        get {
            TypedTextStyle(
                family: TypedTextStyle.Family(rawValue: typedFontFamilyRaw) ?? .system,
                size: typedFontSize,
                bold: typedBold,
                italic: typedItalic,
                underline: typedUnderline
            )
        }
        set {
            typedFontFamilyRaw = newValue.family.rawValue
            typedFontSize = newValue.size
            typedBold = newValue.bold
            typedItalic = newValue.italic
            typedUnderline = newValue.underline
        }
    }

    /// Last time ink or text in this segment changed.
    var updatedAt: Date = Date.now

    /// Whether this segment has any content at all. Lets the notebook skip
    /// recognition, thumbnails and AI for the empty runway ahead of the user.
    var hasContent: Bool = false

    /// The day this page belongs to, as a start-of-day instant — or `nil` for
    /// a page nobody has written on yet.
    ///
    /// A page is dated the moment it first takes ink, never before. That one
    /// rule is what keeps the notebook honest: the blank runway ahead of the
    /// user carries no date, so a week away from the app does not leave seven
    /// empty dated pages to scroll past, and the book skips straight from the
    /// last day someone wrote to the next one.
    ///
    /// It is also why the date never moves. A page belongs to the day its
    /// first stroke landed; writing more on it at one in the morning does not
    /// re-file it under tomorrow, and the notebook does not reshuffle itself
    /// under a pen that is still moving.
    var dayStart: Date?

    var document: NotebookDocument?

    init(
        id: UUID = UUID(),
        index: Int,
        drawingData: Data? = nil,
        typedText: String = "",
        typedTextStyle: TypedTextStyle = .default,
        updatedAt: Date = .now,
        hasContent: Bool = false,
        dayStart: Date? = nil,
        document: NotebookDocument? = nil
    ) {
        self.id = id
        self.index = index
        self.drawingData = drawingData
        self.typedText = typedText
        self.typedFontFamilyRaw = typedTextStyle.family.rawValue
        self.typedFontSize = typedTextStyle.size
        self.typedBold = typedTextStyle.bold
        self.typedItalic = typedTextStyle.italic
        self.typedUnderline = typedTextStyle.underline
        self.updatedAt = updatedAt
        self.hasContent = hasContent
        self.dayStart = dayStart
        self.document = document
    }
}

extension NotebookSegment {
    /// Global Y of this segment's top edge.
    var globalTop: CGFloat { NotebookGeometry.segmentTop(index: index) }
}
