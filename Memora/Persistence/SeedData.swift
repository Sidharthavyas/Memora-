//
//  SeedData.swift
//  Memora
//
//  The notebook you find on first launch.
//
//  Why seed at all
//  ---------------
//  The approved design shows a notebook that has been used. Shipping an empty
//  one would make Home, Timeline, Search and Calendar all render their empty
//  states on day one, which is not the product that was designed.
//
//  What is seeded
//  --------------
//  The six notes from the approved design, written as **real PencilKit
//  strokes** by `HandwritingSynthesizer` — not images, not placeholders. They
//  are erasable, lassoable and readable by Vision exactly like the user's own
//  writing.
//
//  Where they are seeded
//  ---------------------
//  Deliberately far apart, and deliberately deep:
//
//      segment 0   ·  ~y 400      the current page
//      segment 2   ·  ~y 5,000
//      segment 8   ·  ~y 19,000
//      segment 21  ·  ~y 49,000
//      segment 43  ·  ~y 100,000
//
//  That spread is the point. "Go to this note" from the deepest seeded note
//  has to travel ~100,000 notebook units — roughly 40 screens — land on the
//  right ink, and still be correct after the notebook has grown further. A
//  seed set clustered near the top would let a broken location model pass
//  unnoticed.
//
//  Seeding runs once, only when the notebook has no notes at all.
//

import Foundation
import PencilKit
import CoreGraphics

enum SeedData {

    /// One seeded note: where it goes, what it says, and what the notebook
    /// "found" in it.
    private struct Entry {
        let segmentIndex: Int
        let offsetY: CGFloat
        let heading: String
        let body: String
        let summary: String
        let daysAgo: Double
        let people: [String]
        let projects: [String]
        let topics: [String]
        let importantPoints: [String]
        let tasks: [(text: String, priority: TaskPriority, isDone: Bool, dueOffsetDays: Double?)]
        let events: [(title: String, dayOffset: Double, hour: Int, minute: Int, duration: Int, inCalendar: Bool)]
    }

    /// Runs the seed if, and only if, this notebook has never had a note.
    static func seedIfNeeded(store: NotebookStore, documentID: UUID) async {
        guard await store.isEmptyNotebook(documentID: documentID) else { return }

        Log.info(Log.store, "seeding first-run notebook")

        let entries = Self.entries
        let deepest = entries.map(\.segmentIndex).max() ?? 0

        // The notebook has to be long enough to hold the deepest seeded note.
        // These are metadata rows only — no ink is allocated for the segments
        // in between, which is exactly how the notebook behaves in normal use.
        let descriptors = await store.ensureSegments(
            documentID: documentID,
            upToIndex: deepest + NotebookGeometry.extensionBatchSize
        )
        let byIndex = Dictionary(uniqueKeysWithValues: descriptors.map { ($0.index, $0.id) })

        // Synthesis is CPU work on hundreds of strokes: off the main actor.
        let payloads = await _Concurrency.Task.detached(priority: .utility) { () -> [SeedPayload] in
            var out: [SeedPayload] = []
            var synthesizer = HandwritingSynthesizer()

            for entry in entries {
                guard let segmentID = byIndex[entry.segmentIndex] else { continue }

                let x = NotebookGeometry.writingMarginLeading
                let width = NotebookGeometry.paperWidth
                    - NotebookGeometry.writingMarginLeading
                    - NotebookGeometry.writingMarginTrailing

                var strokes: [PKStroke] = []

                // The heading, larger and in the same ink as a real one.
                let headingResult = synthesizer.write(
                    entry.heading,
                    origin: CGPoint(x: x, y: entry.offsetY),
                    width: width,
                    scale: 1.45,
                    widthMultiplier: 1.25
                )
                strokes.append(contentsOf: headingResult.strokes)

                // The body, on the ruled lines below it.
                let bodyResult = synthesizer.write(
                    entry.body,
                    origin: CGPoint(
                        x: x,
                        y: entry.offsetY + headingResult.height + NotebookGeometry.ruleHeight * 0.5
                    ),
                    width: width,
                    scale: 1.0
                )
                strokes.append(contentsOf: bodyResult.strokes)

                let totalHeight = headingResult.height
                    + bodyResult.height
                    + NotebookGeometry.ruleHeight

                out.append(
                    SeedPayload(
                        segmentID: segmentID,
                        segmentIndex: entry.segmentIndex,
                        strokes: strokes,
                        offsetY: entry.offsetY,
                        height: totalHeight
                    )
                )
            }
            return out
        }.value

        // Group the ink by segment — two notes could share one segment — and
        // encode each segment's drawing once.
        var drawingsBySegment: [UUID: [PKStroke]] = [:]
        for payload in payloads {
            drawingsBySegment[payload.segmentID, default: []].append(contentsOf: payload.strokes)
        }

        let writes: [NotebookStore.SegmentWrite] = drawingsBySegment.map { segmentID, strokes in
            NotebookStore.SegmentWrite(
                id: segmentID,
                drawingData: DrawingCodec.encode(PKDrawing(strokes: strokes)),
                typedText: "",
                hasContent: !strokes.isEmpty
            )
        }
        await store.writeSegments(writes)

        // Now the notes themselves, each anchored to its ink.
        var seeded: [(entry: Entry, location: NotebookLocation)] = []
        for (entry, payload) in zip(entries, payloads) {
            let location = NotebookLocation(
                documentID: documentID,
                segmentID: payload.segmentID,
                offsetY: payload.offsetY,
                offsetX: NotebookGeometry.writingMarginLeading,
                height: payload.height
            )
            seeded.append((entry, location))
        }

        await store.insertSeedNotes(
            documentID: documentID,
            notes: seeded.map { pair in
                NotebookStore.SeedNote(
                    title: pair.entry.heading,
                    recognisedText: pair.entry.heading + "\n" + pair.entry.body,
                    summary: pair.entry.summary,
                    location: pair.location,
                    displayPage: pair.entry.segmentIndex + 1,
                    createdAt: Date.now.addingTimeInterval(-pair.entry.daysAgo * 86_400),
                    people: pair.entry.people,
                    projects: pair.entry.projects,
                    topics: pair.entry.topics,
                    importantPoints: pair.entry.importantPoints,
                    tasks: pair.entry.tasks.map {
                        NotebookStore.SeedTask(
                            text: $0.text,
                            priority: $0.priority,
                            isDone: $0.isDone,
                            dueDate: $0.dueOffsetDays.map { Date.now.addingTimeInterval($0 * 86_400) }
                        )
                    },
                    events: pair.entry.events.map {
                        NotebookStore.SeedEvent(
                            title: $0.title,
                            startDate: Self.date(dayOffset: $0.dayOffset, hour: $0.hour, minute: $0.minute),
                            durationMinutes: $0.duration,
                            isInCalendar: $0.inCalendar
                        )
                    }
                )
            }
        )

        // "Continue writing" should land on the most recent writing, which is
        // the shallowest, most recent note — not the top of the notebook.
        if let mostRecent = seeded.min(by: { $0.entry.daysAgo < $1.entry.daysAgo }) {
            await store.recordLastWritingLocation(
                documentID: documentID,
                location: mostRecent.location,
                at: Date.now.addingTimeInterval(-mostRecent.entry.daysAgo * 86_400)
            )
        }

        Log.info(Log.store, "seeded \(seeded.count) notes across \(drawingsBySegment.count) segments")
    }

    private struct SeedPayload: Sendable {
        let segmentID: UUID
        let segmentIndex: Int
        let strokes: [PKStroke]
        let offsetY: CGFloat
        let height: CGFloat
    }

    private static func date(dayOffset: Double, hour: Int, minute: Int) -> Date {
        let calendar = Calendar.memora
        let base = Date.now.addingTimeInterval(dayOffset * 86_400)
        return calendar.date(
            bySettingHour: hour,
            minute: minute,
            second: 0,
            of: base
        ) ?? base
    }

    // MARK: - The approved content
    //
    // The six notes from the approved design, kept verbatim where the design
    // showed them. Dates are relative to launch so the seeded notebook is
    // never stale.

    private static let entries: [Entry] = [
        Entry(
            segmentIndex: 0,
            offsetY: NotebookGeometry.ruleOffset + NotebookGeometry.ruleHeight * 2,
            heading: "Call with Daniel",
            body: """
            migration credit still open — he owes us a number by Friday
            said the old contract ends 31st
            ask about the second seat
            """,
            summary: "Daniel still owes a number on the migration credit by Friday. The old contract ends on the 31st.",
            daysAgo: 0.02,
            people: ["Daniel"],
            projects: ["Migration"],
            topics: ["Contracts", "Pricing"],
            importantPoints: ["The old contract ends on the 31st."],
            tasks: [
                ("Chase Daniel on the migration credit", .high, false, 2),
                ("Ask about the second seat", .medium, false, nil)
            ],
            events: []
        ),
        Entry(
            segmentIndex: 0,
            offsetY: NotebookGeometry.ruleOffset + NotebookGeometry.ruleHeight * 12,
            heading: "Half an idea",
            body: """
            what if the notebook never ends
            you just keep writing and it remembers where things are
            no folders. no files to name.
            """,
            summary: "A sketch of a notebook with no end and no filing — it simply remembers where things are.",
            daysAgo: 0.4,
            people: [],
            projects: ["Memora"],
            topics: ["Product"],
            importantPoints: ["No folders, no files to name."],
            tasks: [],
            events: []
        ),
        Entry(
            segmentIndex: 2,
            offsetY: NotebookGeometry.ruleHeight * 6,
            heading: "Kitchen measurements",
            body: """
            run 2400 wall to wall
            hob wants 600 clear either side
            splashback 60 high — check the tile size first
            fridge 700 deep, door swings left
            """,
            summary: "Kitchen dimensions: a 2,400mm run, 600mm clear either side of the hob, 60mm splashback, 700mm-deep fridge with a left-swinging door.",
            daysAgo: 2.2,
            people: [],
            projects: ["Kitchen"],
            topics: ["Measurements"],
            importantPoints: ["The hob needs 600mm clear on either side."],
            tasks: [("Check the tile size before ordering", .medium, false, nil)],
            events: []
        ),
        Entry(
            segmentIndex: 8,
            offsetY: NotebookGeometry.ruleHeight * 14,
            heading: "Books for the trip",
            body: """
            the dispossessed — le guin
            a river runs through it
            something short for the plane
            """,
            summary: "A short reading list for the trip.",
            daysAgo: 6.0,
            people: [],
            projects: [],
            topics: ["Reading", "Travel"],
            importantPoints: [],
            tasks: [("Pick something short for the plane", .none, true, nil)],
            events: []
        ),
        Entry(
            segmentIndex: 21,
            offsetY: NotebookGeometry.ruleHeight * 9,
            heading: "Onboarding flow",
            body: """
            three screens, not five
            ask for calendar on the last one, with a reason
            never block the notebook behind a permission
            """,
            summary: "Onboarding should be three screens, ask for Calendar last with a reason, and never block the notebook behind a permission.",
            daysAgo: 12.0,
            people: [],
            projects: ["Memora"],
            topics: ["Onboarding", "Design"],
            importantPoints: ["Never block the notebook behind a permission."],
            tasks: [("Cut onboarding to three screens", .medium, true, nil)],
            events: []
        ),
        Entry(
            segmentIndex: 43,
            offsetY: NotebookGeometry.ruleHeight * 4,
            heading: "Ashford — pricing",
            body: """
            Priya wants the scope back before the review
            three tiers, not four — the middle one is the story
            they will ask about the annual discount, hold at 15
            review call thursday
            """,
            summary: "Ashford pricing: three tiers with the middle one leading, hold the annual discount at 15%, and Priya needs the scope back before the review.",
            daysAgo: 21.0,
            people: ["Priya"],
            projects: ["Ashford"],
            topics: ["Pricing", "Scope"],
            importantPoints: ["Hold the annual discount at 15%.", "Three tiers, not four."],
            tasks: [("Send Priya the scope", .urgent, false, 1)],
            events: [("Ashford review call", 3, 11, 0, 60, false)]
        )
    ]
}
