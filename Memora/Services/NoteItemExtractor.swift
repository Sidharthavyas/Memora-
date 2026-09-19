//
//  NoteItemExtractor.swift
//  Memora
//
//  On-device extraction of tasks and dates from a note's own text.
//
//  Why this exists
//  ---------------
//  Memora asks the cloud for exactly one thing: a Daily Summary, once a day.
//  That is deliberately cheap and private, but it left a hole in the product:
//  a line the reader wrote at 10:00 — "tomorrow call with alwaysON 12 PM" —
//  had nothing to put it in Today's Tasks or in the "not on your calendar
//  yet" card until the evening. The writing was saved and searchable, and the
//  one thing the notebook is *for* — noticing that you wrote down something
//  you have to do — did not happen.
//
//  So the first pass is local, immediate and deterministic: Foundation's own
//  data detector for the date, and a small vocabulary for whether a line is
//  something to do, something at a time, or neither. It runs on the same
//  recognition pass that produces the note, needs no network, and produces
//  the same value types whether the text came from Apple Pencil OCR or the
//  keyboard.
//
//  Source-of-truth hierarchy is unchanged:
//
//      original PKDrawing  →  recognisedText  →  extraction
//
//  Everything this file returns is derived and disposable. It is recomputed
//  from the note's current text on every pass, which is what lets a task
//  disappear when the sentence that produced it is erased.
//

import Foundation

struct NoteItemExtractor {

    /// Something the reader has to do.
    struct Task: Sendable, Equatable {
        let text: String
        let priority: TaskPriority
        let dueDate: Date?

        /// True when the same line also produced an event. The task is still
        /// real — it belongs in Today's Tasks — but the page gets one margin
        /// glyph for the line, not two stacked on the same ruled line.
        let mirrorsEvent: Bool
    }

    /// Something that happens at a time.
    struct Event: Sendable, Equatable {
        let title: String
        let startDate: Date
        let durationMinutes: Int
        let isAllDay: Bool
    }

    struct Result: Sendable, Equatable {
        var tasks: [Task] = []
        var events: [Event] = []

        var isEmpty: Bool { tasks.isEmpty && events.isEmpty }
    }

    /// A note region is a few lines of handwriting, not a document. Caps keep
    /// one runaway page from filling the aside with forty suggestions.
    static let maxItemsPerKind = 8

    /// Longest line still treated as one item. Beyond this it is prose.
    private static let maxLineLength = 240

    /// Default hour for a date written without a time, used when the reader
    /// turns "all day" off in the confirmation sheet.
    private static let allDayHour = 9

    // MARK: - Entry point

    /// Extracts tasks and events from one note's text.
    ///
    /// `now` and `calendar` are injected so the behaviour is testable; the
    /// data detector resolves "tomorrow" against the current date itself.
    static func extract(
        from text: String,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> Result {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Result() }
        guard let detector = try? NSDataDetector(
            types: NSTextCheckingResult.CheckingType.date.rawValue
        ) else { return Result() }

        var result = Result()

        for rawLine in trimmed.split(whereSeparator: \.isNewline) {
            if result.tasks.count >= maxItemsPerKind && result.events.count >= maxItemsPerKind {
                break
            }

            let marked = stripListMarkers(String(rawLine))
            let (body, priority) = stripPriority(from: marked.body)
            guard body.count >= 3, body.count <= maxLineLength else { continue }

            let schedule = schedule(in: body, detector: detector, calendar: calendar)
            let subject = subject(of: body, removing: schedule?.ranges ?? [])
            // A bare date with nothing else on the line names no task and no
            // event. Keeping it would put "Tomorrow" in the reader's aside.
            guard subject.count >= 3 else { continue }

            let lowered = body.lowercased()
            let isTask = looksLikeTask(
                subject: subject,
                line: lowered,
                hadListMarker: marked.hadMarker
            )
            let isEvent = schedule.map {
                looksLikeEvent(line: lowered, hasTime: $0.hasTime, subject: subject, isTask: isTask)
            } ?? false

            if isEvent, let schedule, result.events.count < maxItemsPerKind {
                result.events.append(
                    Event(
                        title: headline(subject),
                        startDate: schedule.date,
                        durationMinutes: 60,
                        isAllDay: !schedule.hasTime
                    )
                )
            }

            if isTask, result.tasks.count < maxItemsPerKind {
                result.tasks.append(
                    Task(
                        text: headline(subject),
                        priority: priority,
                        dueDate: schedule?.date,
                        mirrorsEvent: isEvent
                    )
                )
            }
        }

        return result
    }

    // MARK: - Classification

    /// Verbs that open a line the reader is telling themselves to do. Matched
    /// against the *first* word of the subject, so "call with alwaysON" is a
    /// task while "the call went well" is not.
    private static let actionVerbs: Set<String> = [
        "add", "apply", "arrange", "ask", "book", "bring", "buy", "cancel",
        "charge", "check", "clean", "collect", "complete", "confirm", "call",
        "deposit", "draft", "drop", "email", "file", "fill", "find", "finish",
        "fix", "follow", "get", "give", "install", "invite", "mail", "make",
        "message", "move", "order", "organise", "organize", "pack", "pay",
        "ping", "plan", "post", "practise", "practice", "prepare", "print",
        "publish", "read", "register", "remind", "renew", "reply", "reschedule",
        "reserve", "respond", "return", "review", "revise", "run", "schedule",
        "send", "share", "ship", "sign", "study", "submit", "sync", "take",
        "talk", "tell", "text", "transfer", "update", "upload", "water",
        "write"
    ]

    /// Phrases that make a line a task wherever they appear in it.
    private static let taskCues: [String] = [
        "need to", "needs to", "have to", "has to", "must ", "should ",
        "don't forget", "dont forget", "do not forget", "remember to",
        "to-do", "todo", "action item", "follow up", "make sure", "chase up"
    ]

    /// Nouns that name something happening at a time rather than something to
    /// do. Deliberately narrow: "review" and "deadline" are things you do, so
    /// they are not here, and a bare "call" is a task unless it is a "call
    /// with" somebody.
    private static let eventCues: [String] = [
        "meeting", "meet ", "meet@", "standup", "stand-up", "stand up",
        "catch up", "catchup", "1:1", "one on one", "interview", "appointment",
        "appt", "lunch", "dinner", "breakfast", "brunch", "coffee", "drinks",
        "demo", "presentation", "webinar", "conference", "class", "lecture",
        "exam", "flight", "train", "party", "birthday", "anniversary",
        "wedding", "doctor", "dentist", "clinic", "session", "visit", "trip",
        "call with", "call w/", "sync with", "chat with"
    ]

    private static func looksLikeTask(
        subject: String,
        line: String,
        hadListMarker: Bool
    ) -> Bool {
        // A question is a thought, not an instruction.
        if subject.hasSuffix("?") { return false }
        if hadListMarker { return true }
        if taskCues.contains(where: { line.contains($0) }) { return true }
        guard let first = subject
            .lowercased()
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .first
        else { return false }
        return actionVerbs.contains(String(first).trimmingCharacters(in: .punctuationCharacters))
    }

    private static func looksLikeEvent(
        line: String,
        hasTime: Bool,
        subject: String,
        isTask: Bool
    ) -> Bool {
        if eventCues.contains(where: { line.contains($0) }) { return true }
        // A clock time is the strongest signal there is: nobody writes
        // "12 PM" beside something that does not happen at 12 PM.
        if hasTime { return true }
        // A short dated jotting that names somebody or something in
        // particular — "Ana's birthday 12 Aug" — is the date the approved Home
        // card promises to offer. The proper-noun test is what keeps a dated
        // shopping list ("milk and eggs tomorrow") out of the reader's
        // calendar suggestions, and a dated line that already reads as a task
        // keeps its due date instead of becoming an appointment.
        guard !isTask else { return false }
        let words = subject.split(separator: " ")
        guard words.count <= 4 else { return false }
        return words.contains { word in
            word.contains("\u{2019}s") || word.contains("'s")
                || (word.first?.isUppercase ?? false)
        }
    }

    // MARK: - Dates

    private struct Schedule {
        let date: Date
        /// True when the writing named a clock time, not just a day.
        let hasTime: Bool
        /// The parts of the line the date occupied, removed from the subject.
        let ranges: [NSRange]
    }

    private static func schedule(
        in line: String,
        detector: NSDataDetector,
        calendar: Calendar
    ) -> Schedule? {
        let ns = line as NSString
        let matches = detector
            .matches(in: line, options: [], range: NSRange(location: 0, length: ns.length))
            .filter { $0.date != nil }
        guard !matches.isEmpty else { return nil }

        var dayMatch: NSTextCheckingResult?
        var timeMatch: NSTextCheckingResult?
        var ranges: [NSRange] = []

        for match in matches {
            let fragment = ns.substring(with: match.range)
            let carriesDay = namesADay(fragment)
            let carriesTime = namesATime(fragment)
            guard carriesDay || carriesTime else { continue }
            if carriesDay, dayMatch == nil { dayMatch = match }
            if carriesTime, timeMatch == nil { timeMatch = match }
            ranges.append(match.range)
        }

        // "12 PM" on its own line is a time; "next week" is a day. Anything
        // the detector matched that reads as neither is left in the subject.
        switch (dayMatch, timeMatch) {
        case let (day?, time?) where day.range == time.range:
            guard let date = day.date else { return nil }
            return Schedule(date: date, hasTime: true, ranges: ranges)

        case let (day?, time?):
            guard let dayDate = day.date, let timeDate = time.date else { return nil }
            let clock = calendar.dateComponents([.hour, .minute], from: timeDate)
            let merged = calendar.date(
                bySettingHour: clock.hour ?? allDayHour,
                minute: clock.minute ?? 0,
                second: 0,
                of: dayDate
            )
            return Schedule(date: merged ?? dayDate, hasTime: true, ranges: ranges)

        case let (day?, nil):
            guard let dayDate = day.date else { return nil }
            let normalised = calendar.date(
                bySettingHour: allDayHour, minute: 0, second: 0, of: dayDate
            )
            return Schedule(date: normalised ?? dayDate, hasTime: false, ranges: ranges)

        case let (nil, time?):
            guard let date = time.date else { return nil }
            return Schedule(date: date, hasTime: true, ranges: ranges)

        case (nil, nil):
            return nil
        }
    }

    private static let timePattern = try? NSRegularExpression(
        pattern: "\\b(\\d{1,2}\\s*[:.]\\s*\\d{2}|\\d{1,2}\\s*(a\\.?m\\.?|p\\.?m\\.?)|noon|midday|midnight)",
        options: [.caseInsensitive]
    )

    private static let dayPattern = try? NSRegularExpression(
        pattern: "\\b(today|tonight|tomorrow|tmrw|yesterday|mon|monday|tue|tues|tuesday|wed|weds|wednesday|thu|thur|thurs|thursday|fri|friday|sat|saturday|sun|sunday|jan|january|feb|february|mar|march|apr|april|may|jun|june|jul|july|aug|august|sep|sept|september|oct|october|nov|november|dec|december|weekend|next\\s+\\w+|this\\s+\\w+|\\d{1,2}\\s*[/-]\\s*\\d{1,2}|\\d{1,2}(st|nd|rd|th))\\b",
        options: [.caseInsensitive]
    )

    private static func namesATime(_ fragment: String) -> Bool {
        matches(timePattern, in: fragment)
    }

    private static func namesADay(_ fragment: String) -> Bool {
        matches(dayPattern, in: fragment)
    }

    private static func matches(_ expression: NSRegularExpression?, in fragment: String) -> Bool {
        guard let expression else { return false }
        let ns = fragment as NSString
        return expression.firstMatch(
            in: fragment,
            options: [],
            range: NSRange(location: 0, length: ns.length)
        ) != nil
    }

    // MARK: - Text tidying

    private struct MarkedLine {
        let body: String
        /// True when the reader wrote a bullet, dash or checkbox — which is a
        /// list, which is a task, whatever words follow.
        let hadMarker: Bool
    }

    private static func stripListMarkers(_ line: String) -> MarkedLine {
        var body = line.trimmingCharacters(in: .whitespaces)
        var hadMarker = false

        let checkboxes = ["- [ ]", "- [x]", "[ ]", "[x]", "[]", "☐", "☑", "✓", "•", "◦", "‣", "*", "–", "—", "-", "+", ">"]
        var didStrip = true
        while didStrip {
            didStrip = false
            for marker in checkboxes where body.lowercased().hasPrefix(marker) {
                body = String(body.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
                hadMarker = true
                didStrip = true
                break
            }
        }

        for prefix in ["todo:", "to do:", "to-do:", "task:", "action:"]
        where body.lowercased().hasPrefix(prefix) {
            body = String(body.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            hadMarker = true
            break
        }

        return MarkedLine(body: body, hadMarker: hadMarker)
    }

    /// Reads and removes the reader's own urgency marks. `!!!` and "urgent"
    /// mean the same thing to a person, so they mean the same thing here —
    /// and neither belongs in the text of the task afterwards.
    private static func stripPriority(from line: String) -> (String, TaskPriority) {
        var body = line
        var priority = TaskPriority.none

        let keywords: [(String, TaskPriority)] = [
            ("urgent", .urgent), ("asap", .urgent), ("critical", .urgent),
            ("high priority", .high), ("important", .high)
        ]

        for (keyword, level) in keywords where body.lowercased().contains(keyword) {
            if level.rank < priority.rank { priority = level }
            while let found = body.range(of: keyword, options: [.caseInsensitive]) {
                body.replaceSubrange(found, with: " ")
            }
        }

        // Bangs, which is how urgency is actually written by hand.
        let bangs = body.filter { $0 == "!" }.count
        if bangs > 0 {
            let fromBangs: TaskPriority = bangs >= 3 ? .urgent : (bangs == 2 ? .high : .medium)
            if fromBangs.rank < priority.rank { priority = fromBangs }
            body = body.replacingOccurrences(of: "!", with: " ")
        }

        let collapsed = body
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " -\u{2013}\u{2014},:;\u{B7}"))

        return (collapsed, priority)
    }

    /// The line with the date phrases taken out, so a task reads "Call with
    /// alwaysON" and the time lives in `dueDate` where the app can use it.
    private static func subject(of line: String, removing ranges: [NSRange]) -> String {
        let ns = NSMutableString(string: line)
        for range in ranges.sorted(by: { $0.location > $1.location }) {
            guard range.location >= 0, NSMaxRange(range) <= ns.length else { continue }
            ns.replaceCharacters(in: range, with: " ")
        }

        var text = (ns as String)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        // Prepositions and separators the date left behind at either end.
        let edges = ["on", "at", "by", "from", "for", "in", "this", "next", "of", "-", "–", "—", ",", ":", ";", "@", "·"]
        var didTrim = true
        while didTrim {
            didTrim = false
            text = text.trimmingCharacters(in: CharacterSet(charactersIn: " -–—,:;·@"))
            let words = text.split(separator: " ").map(String.init)
            guard words.count > 1 else { break }
            if let first = words.first, edges.contains(first.lowercased()) {
                text = words.dropFirst().joined(separator: " ")
                didTrim = true
                continue
            }
            if let last = words.last, edges.contains(last.lowercased()) {
                text = words.dropLast().joined(separator: " ")
                didTrim = true
            }
        }

        return text
    }

    /// Sentence case, and only that. The reader's own capitalisation inside
    /// the line is left exactly as written — "alwaysON" is somebody's name.
    private static func headline(_ text: String) -> String {
        guard let first = text.first else { return text }
        let capitalised = String(first).uppercased() + text.dropFirst()
        guard capitalised.count > maxLineLength else { return capitalised }
        return String(capitalised.prefix(maxLineLength - 1)) + "…"
    }
}
