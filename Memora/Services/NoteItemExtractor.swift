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
#if canImport(UIKit)
import UIKit
#endif

struct NoteItemExtractor {

    /// Something the reader has to do.
    struct Task: Sendable, Equatable {
        let text: String
        let priority: TaskPriority
        let dueDate: Date?

        /// True when the writing named a clock time, not just a day.
        ///
        /// Carried because a due date alone cannot be told apart from the
        /// notebook's own default hour, and the difference decides whether
        /// offering this on the calendar produces an all-day entry or a
        /// 12 o'clock one.
        let dueHasTime: Bool

        /// True when the same line also produced an event. The task is still
        /// real — it belongs in Today's Tasks — but the page gets one margin
        /// glyph for the line, not two stacked on the same ruled line.
        let mirrorsEvent: Bool

        /// The dated thing this line was pointing at when it did not name a
        /// time of its own — "remind me of that", written under a meeting.
        /// Set only when the reference was resolved, and carried so the
        /// notebook can say *which* thing the reminder is for.
        var referentTitle: String? = nil

        init(
            text: String,
            priority: TaskPriority,
            dueDate: Date?,
            dueHasTime: Bool = false,
            mirrorsEvent: Bool,
            referentTitle: String? = nil
        ) {
            self.text = text
            self.priority = priority
            self.dueDate = dueDate
            self.dueHasTime = dueHasTime
            self.mirrorsEvent = mirrorsEvent
            self.referentTitle = referentTitle
        }
    }

    /// The last dated thing the reader named, kept so a line that only points
    /// back at it can be given the same time.
    ///
    /// This is what closes the gap the page geometry opens. Memora splits
    /// writing into notes by looking at blank paper, which is right — but it
    /// means "Meeting with OS tomorrow 12 PM" and the "remind me of that"
    /// written under it can land in two different notes, and the second one
    /// then names no time at all. The anchor travels with the reading order
    /// so the reference survives the split.
    struct Anchor: Sendable, Equatable {
        let title: String
        let date: Date
        /// True when the writing named a clock time, not just a day.
        let hasTime: Bool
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

        /// The dated thing this text ended on, offered to whatever the reader
        /// wrote next. Deliberately only what *this* text named: an anchor is
        /// passed one step down the page, not broadcast to the rest of it, so
        /// a date at the top of a page cannot attach itself to an unrelated
        /// line at the bottom.
        var trailingAnchor: Anchor? = nil

        var isEmpty: Bool { tasks.isEmpty && events.isEmpty }
    }

    /// How this reading is stamped on a note, so an improved extractor is
    /// allowed to look again.
    ///
    /// Each note's text is read once and the result recorded, which is what
    /// stops every launch from resurrecting suggestions the reader has
    /// dismissed. The cost is that a *fixed* extractor never gets to re-read
    /// a notebook that was already read wrongly: the writing has not changed,
    /// so the notebook is content, and a task dated to the wrong day sits
    /// there forever. Bumping this is how a fix reaches writing that already
    /// exists — one re-read per note, then quiet again.
    ///
    /// Bump it whenever a change here would produce a different reading of
    /// the same words.
    ///
    ///   1 — first local extraction
    ///   2 — date-word repair no longer eats the day of the month; a date on
    ///       its own ruled line joins the writing beside it; cues match on
    ///       word boundaries; wider verb and event vocabulary
    static let version = 2

    /// Most one note region can offer of each kind.
    ///
    /// A cap still has to exist — a page of prose that trips the classifier
    /// should not be able to post forty suggestions — but 8 was too mean for
    /// the thing people actually write: a page of a dozen or more jobs, every
    /// one of them real, of which the reader silently got the first eight.
    /// The aside pages its list rather than growing without end, so a longer
    /// reading costs a page turn, not a scroll.
    static let maxItemsPerKind = 30

    /// Longest line still treated as one item. Beyond this it is prose.
    private static let maxLineLength = 240

    /// Default hour for a date written without a time, used when the reader
    /// turns "all day" off in the confirmation sheet.
    private static let allDayHour = 9

    // MARK: - Entry point

    /// Extracts tasks and events from one note's text.
    ///
    /// `inheriting` is the dated thing the writing immediately above this text
    /// named, if any. It is what lets "remind me of that" keep the meeting's
    /// time after the page geometry has put the two lines in separate notes.
    ///
    /// `now` and `calendar` are injected so the behaviour is testable; the
    /// data detector resolves "tomorrow" against the current date itself.
    static func extract(
        from text: String,
        inheriting inherited: Anchor? = nil,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> Result {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Result() }
        guard let detector = try? NSDataDetector(
            types: NSTextCheckingResult.CheckingType.date.rawValue
        ) else { return Result() }

        var result = Result()

        // One dictionary for the whole extraction. See `repairDateWords`.
        let dictionary = WordChecker()

        // What the line before pointed at. Starts as whatever the writing
        // above this note left behind, and is replaced the moment this text
        // names a date of its own.
        var anchor = inherited
        var anchorIsLocal = false

        for rawLine in logicalLines(in: trimmed, dictionary: dictionary) {
            if result.tasks.count >= maxItemsPerKind && result.events.count >= maxItemsPerKind {
                break
            }

            let marked = stripListMarkers(String(rawLine))
            let (stripped, priority) = stripPriority(from: marked.body)
            // Handwriting reaches here one character short of correct, and the
            // words that have to be exact are precisely the ones a date
            // detector reads. Repair those before detection, not after.
            let repaired = repairDateWords(in: stripped, dictionary: dictionary)
            guard repaired.count >= 3, repaired.count <= maxLineLength else { continue }

            // "Call Priya at 5 pm and send the report by tomorrow morning" is
            // two jobs with two times. Each clause is read as its own line.
            for body in clauses(of: repaired) {

            let schedule = schedule(in: body, detector: detector, calendar: calendar, now: now)
            let subject = subject(of: body, removing: schedule?.ranges ?? [])
            // A bare date with nothing else on the line names no task and no
            // event. Keeping it would put "Tomorrow" in the reader's aside.
            guard subject.count >= 3 else { continue }
            // And a subject with no word in it names nothing at all. A task
            // called "clntmeetonday" is not a task the reader can act on; it
            // is recognition debris wearing a task's clothes, and it reaches
            // Today's Tasks, the upcoming dates and — through the note title —
            // every list in the app.
            guard looksLikeLanguage(subject, dictionary: dictionary) else { continue }

            let scanned = normalised(body)

            // "Do not schedule anything on Sunday", "No meetings on Sunday":
            // the reader is ruling something out. Nothing is made of it.
            if negatesScheduling(scanned) { continue }

            let isTask = looksLikeTask(
                subject: subject,
                line: scanned,
                hadListMarker: marked.hadMarker
            )
            // A cancellation is never the thing it cancels. "Cancel tomorrow's
            // meeting" may be something to do; it is not a meeting to add.
            let cancels = cancellationCues.contains { contains($0, in: scanned) }
            let isEvent = !cancels && (schedule.map {
                looksLikeEvent(line: scanned, hasTime: $0.hasTime, subject: subject, isTask: isTask)
            } ?? false)

            if isEvent, let schedule, result.events.count < maxItemsPerKind {
                result.events.append(
                    Event(
                        title: headline(subject),
                        startDate: schedule.date,
                        durationMinutes: schedule.durationMinutes.map { min(max($0, 15), 24 * 60) } ?? 60,
                        isAllDay: !schedule.hasTime
                    )
                )
            }

            if isTask, result.tasks.count < maxItemsPerKind {
                // A line with no time of its own that points back at one —
                // "remind me of that" — is given the time it was pointing at.
                // A line that names its own time keeps it; the reference is
                // only ever used to fill a gap, never to overrule the writing.
                let backReference = schedule == nil ? reference(in: subject) : nil
                let referent = backReference == nil ? nil : anchor

                result.tasks.append(
                    Task(
                        // A line that names nothing of its own reads as
                        // nothing in a list of reminders. "Remind me of that"
                        // in the Reminders app is useless; the thing it was
                        // pointing at is the reminder the reader meant.
                        text: headline(
                            backReference == .whole && referent != nil
                                ? referent!.title
                                : subject
                        ),
                        priority: priority,
                        dueDate: schedule?.date ?? referent?.date,
                        dueHasTime: schedule?.hasTime ?? referent?.hasTime ?? false,
                        mirrorsEvent: isEvent,
                        referentTitle: referent?.title
                    )
                )
            }

            // This line becomes what the next one can point back at, but only
            // when the reader actually wrote a date here and it named something.
            if let schedule, isEvent || isTask {
                anchor = Anchor(
                    title: headline(subject),
                    date: schedule.date,
                    hasTime: schedule.hasTime
                )
                anchorIsLocal = true
            }
            }
        }

        result.tasks = withoutFragments(result.tasks)

        // Only an anchor this text produced is offered onward. An inherited
        // one has already been used here and is not relayed further down the
        // page, which keeps a single date from attaching itself to everything
        // written after it.
        result.trailingAnchor = anchorIsLocal ? anchor : nil
        return result
    }

    /// Drops a task that is only part of another one.
    ///
    /// A safety net under `logicalLines`: when a wrap is missed, the reader
    /// ends up with both "Send the deck" and "Send the deck to the design
    /// team", which is one job described twice. The longer reading is the one
    /// that survives, and anything the reader has dated keeps its date.
    private static func withoutFragments(_ tasks: [Task]) -> [Task] {
        guard tasks.count > 1 else { return tasks }
        return tasks.enumerated().filter { index, task in
            let mine = task.text.lowercased()
            return !tasks.enumerated().contains { otherIndex, other in
                guard otherIndex != index else { return false }
                let theirs = other.text.lowercased()
                guard theirs.count > mine.count, theirs.contains(mine) else { return false }
                // Equal-length duplicates would otherwise delete each other;
                // only a strictly longer reading absorbs a shorter one.
                return true
            }
        }.map(\.element)
    }

    // MARK: - One thought, however many ruled lines it took

    /// Groups the recogniser's *visual* lines into the thoughts they belong to.
    ///
    /// Vision returns one line per line of handwriting, which is a fact about
    /// the paper and not about what the reader meant. A single instruction
    /// written across three ruled lines used to arrive here as three lines and
    /// leave as three tasks — the reader wrote one thing and got a list.
    ///
    /// Joining is deliberately cautious, because merging two real items loses
    /// one of them. Only two seams are treated as a wrap, and both are places
    /// where a sentence was obviously cut mid-phrase:
    ///
    ///   * the next line opens with a word that can only continue a thought
    ///     ("to the design team", "and the invoices")
    ///   * this line ends on one, or on a comma or dash
    ///
    /// A bullet, dash or checkbox always starts a new item, whatever the
    /// words around it say, and a line that ended in a full stop is finished.
    static func logicalLines(in text: String) -> [String] {
        logicalLines(in: text, dictionary: WordChecker())
    }

    /// The same grouping, given a dictionary to share.
    ///
    /// One of the seams below has to ask whether two fragments are halves of
    /// one word, and that question needs the lexicon. See `repairDateWords`
    /// for why the checker is passed down rather than built per line.
    static func logicalLines(in text: String, dictionary: WordChecker) -> [String] {
        let raw = text
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard raw.count > 1 else { return raw }

        var joined: [String] = []
        for line in raw {
            guard let previous = joined.last,
                  continues(previous, with: line, dictionary: dictionary) else {
                joined.append(line)
                continue
            }
            joined[joined.count - 1] = previous + " " + line
        }

        return attachingBareSchedules(joined, dictionary: dictionary)
    }

    /// Second pass: gives a line that turned out to be nothing but a date to
    /// the writing above it.
    ///
    /// `continues` already refuses to leave a bare date standing on its own,
    /// but it has to decide at the seam, on the words exactly as recognition
    /// produced them — and a misspelt date word is not yet a date word. "call
    /// the vet" over "tomorr" / "ow" is the shape: only once the two halves
    /// have been joined by the first pass is there a "tomorrow" there to
    /// recognise, and by then the decision about the line above has been made.
    ///
    /// So the question is asked again, on the repaired text, once the tears
    /// are closed. The repair is used for the *decision* only — the reader's
    /// own words are what gets joined, and the real repair happens later on
    /// the whole line, where it can see everything around it.
    private static func attachingBareSchedules(
        _ lines: [String],
        dictionary: WordChecker
    ) -> [String] {
        guard lines.count > 1 else { return lines }

        var result: [String] = []
        for line in lines {
            guard let previous = result.last else {
                result.append(line)
                continue
            }
            // The same structural guards the first pass answers to. A bullet
            // is a new item and a finished sentence is finished, however the
            // line below it reads.
            guard !stripListMarkers(line).hadMarker,
                  let last = previous.last, !".?!:".contains(last),
                  previous.count + line.count + 1 <= maxLineLength,
                  !namesOnlyASchedule(previous),
                  namesOnlyASchedule(repairDateWords(in: line, dictionary: dictionary))
            else {
                result.append(line)
                continue
            }
            result[result.count - 1] = previous + " " + line
        }
        return result
    }

    /// Words that cannot open a thought, only carry one on.
    ///
    /// Kept to function words with no life of their own. Anything that can
    /// legitimately start a line the reader meant as separate — "before",
    /// "after", "remind", a verb — is absent on purpose.
    private static let continuationWords: Set<String> = [
        "and", "or", "but", "with", "to", "for", "of", "in", "on", "at",
        "from", "by", "the", "a", "an", "into", "onto", "than", "via",
        "about", "along", "across", "towards", "toward", "between", "among"
    ]

    /// Words that finish a clock time and cannot begin anything.
    ///
    /// "5" at the end of one ruled line and "pm" at the start of the next is
    /// one time of day, and it is where a reader's hand runs out of paper
    /// most often — a time is the last thing on the line because it is the
    /// last thing they wrote. Split, the detector sees a bare "5" and no
    /// time at all, and the whole appointment is lost with it.
    private static let clockEnders: Set<String> = [
        "am", "pm", "a", "p", "oclock", "clock", "hrs", "hr", "noon", "midnight"
    ]

    private static func continues(
        _ previous: String,
        with line: String,
        dictionary: WordChecker
    ) -> Bool {
        // A list marker is the reader saying "new item" in their own hand.
        guard !stripListMarkers(line).hadMarker else { return false }
        // A sentence that ended, ended — and a line ending in a colon is a
        // heading over what follows, not the first half of it.
        guard let last = previous.last, !".?!:".contains(last) else { return false }
        // Two lines that together are no longer a line are two items.
        guard previous.count + line.count + 1 <= maxLineLength else { return false }

        // A line that is nothing but a date names nothing on its own, and on
        // its own it is thrown away. Whichever side of the seam it fell,
        // it belongs to the writing next to it: "12 PM tomorrow" over "meet"
        // is one appointment written across two ruled lines, and reading it
        // as two lines is how the reader got neither.
        if namesOnlyASchedule(previous) || namesOnlyASchedule(line) { return true }

        let opener = firstWord(of: line)
        let closer = lastWord(of: previous)

        // "…uwais on 5" / "pm, tomorrow". Guarded on the previous line ending
        // in a digit rather than on the opener alone, because that is what
        // makes it a torn clock time and not a sentence that happens to start
        // with one of these words.
        if clockEnders.contains(opener), closer.contains(where: \.isNumber) { return true }

        // A word recognition tore in half at the end of a ruled line —
        // "tomorr" / "ow". `repairDateWords` already glues these back
        // together, but only ever within one line, so a tear that happened at
        // the seam was the one place it could not reach: the two halves were
        // never adjacent for it to see. Joining the lines is what puts them
        // next to each other.
        if joinsATornDateWord(closer, opener, dictionary: dictionary) { return true }

        if continuationWords.contains(opener) { return true }
        if continuationWords.contains(closer) { return true }
        // "…send the deck to Priya," — a trailing comma or dash is a wrap.
        return ",-–—/".contains(previous.last!)
    }

    /// Whether the last word of one line and the first word of the next are
    /// two halves of a single date word.
    ///
    /// Every guard `canJoin` makes applies here for the same reasons — a
    /// fragment with a digit is a date's day, two real English words are two
    /// real words — and the joined form still has to land within one edit of
    /// a date word long enough to have been torn at all. That is a narrow
    /// enough question to answer at a line seam, where a wrong answer welds
    /// two separate items into one.
    private static func joinsATornDateWord(
        _ closer: String,
        _ opener: String,
        dictionary: WordChecker
    ) -> Bool {
        guard !closer.isEmpty, !opener.isEmpty else { return false }
        guard canJoin(closer, opener, dictionary: dictionary) else { return false }
        guard let repaired = closestDateWord(to: closer + opener, allowingDistance: 1) else {
            return false
        }
        return repaired.count >= minimumJoinedDateWord
    }

    /// Words that sit around a written date without naming anything.
    private static let scheduleFiller: Set<String> = [
        "on", "at", "by", "from", "to", "this", "next", "the", "a", "of",
        "am", "pm", "a m", "p m", "o", "clock", "oclock", "hrs", "hr",
        "sharp", "around", "approx", "about", "st", "nd", "rd", "th"
    ]

    /// Whether a whole line is a written date and nothing else.
    ///
    /// "12 PM tomorrow", "Friday 3pm", "21 September" — lines a reader writes
    /// beside a thing rather than instead of it. Detection alone is not
    /// enough to decide this: "Call mom tomorrow" also contains a date, and
    /// it names its own subject.
    static func namesOnlyASchedule(_ line: String) -> Bool {
        let body = stripListMarkers(line).body
        guard matches(timePattern, in: body) || matches(dayPattern, in: body) else { return false }

        let tokens = body
            .lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != ":" })
            .map(String.init)
        guard !tokens.isEmpty else { return false }

        return tokens.allSatisfy { token in
            if dateVocabulary.contains(token) { return true }
            if scheduleFiller.contains(token) { return true }
            if token.allSatisfy({ $0.isNumber || $0 == ":" }) { return true }
            return matches(timePattern, in: token) || matches(dayPattern, in: token)
        }
    }

    private static func firstWord(of line: String) -> String {
        line.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .first
            .map(String.init) ?? ""
    }

    private static func lastWord(of line: String) -> String {
        line.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .last
            .map(String.init) ?? ""
    }

    // MARK: - Pointing back at something already written

    /// How a line refers to writing above it.
    enum Reference: Sendable, Equatable {
        /// The line names nothing of its own: "remind me of that".
        case whole
        /// The line has its own subject and points at a time it does not
        /// restate: "send the deck before that".
        case qualified
    }

    /// Words that point at something the reader already wrote down rather
    /// than naming it again.
    private static let referringWords: Set<String> = [
        "that", "this", "it", "these", "those", "them", "above", "same", "there"
    ]

    /// Words that carry no subject. A line made only of these — with or
    /// without a referring word — has told us to remember something without
    /// saying what, which is exactly when the line above is the answer.
    private static let carrierWords: Set<String> = [
        "remind", "reminder", "reminders", "reminding", "remember", "forget",
        "forgot", "dont", "don", "do", "not", "also", "please", "pls", "plz",
        "me", "my", "us", "we", "i", "of", "about", "for", "to", "the", "a",
        "an", "and", "again", "set", "add", "put", "make", "sure", "keep",
        "in", "mind", "up", "on", "at", "need", "needs", "have", "has",
        "must", "should", "before", "after", "ahead", "too", "as", "well"
    ]

    /// Prepositional back-references. A line that carries its own subject only
    /// inherits a time when it points at one this explicitly — otherwise every
    /// sentence containing the word "this" would start collecting dates.
    private static let referringPhrases: [String] = [
        "for that", "of that", "about that", "before that", "after that",
        "for this", "of this", "about this", "before this", "after this",
        "for it", "of it", "about it", "before it", "after it",
        "same day", "same time", "that day", "that time"
    ]

    /// Whether a line points back at something dated, and how much of itself
    /// it leaves unsaid.
    static func reference(in subject: String) -> Reference? {
        let lowered = subject.lowercased()
        let words = lowered
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
        guard !words.isEmpty else { return nil }

        // A single letter is never a subject — it is the tail of "don't"
        // after the apostrophe, or a stray mark recognition kept.
        let namesNothingElse = words.allSatisfy {
            $0.count < 2 || referringWords.contains($0) || carrierWords.contains($0)
        }
        if namesNothingElse {
            // "Remind me" with nothing after it is still a back-reference;
            // "and also" is not, so one of the two has to be present.
            let pointsBack = words.contains { referringWords.contains($0) }
            let asksToRemember = words.contains {
                $0 == "remind" || $0 == "reminder" || $0 == "reminding"
                    || $0 == "remember" || $0 == "forget" || $0 == "forgot"
            }
            return (pointsBack || asksToRemember) ? .whole : nil
        }

        return referringPhrases.contains(where: { lowered.contains($0) }) ? .qualified : nil
    }

    // MARK: - Clauses, cancellations and negations

    /// A line split where a second, independent job begins: "… and send the
    /// report …", "…; call Priya". Only when the second part opens with an
    /// action verb and the first part is a job of its own, so "milk and
    /// eggs" and "meeting with Ana and Ben" stay whole.
    static func clauses(of line: String) -> [String] {
        let separators = [" and then ", ", and ", " and ", "; "]
        for separator in separators {
            guard let range = line.range(of: separator, options: .caseInsensitive) else { continue }
            let head = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            let tail = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            let tailFirst = tail.split(separator: " ").first.map { String($0).lowercased() } ?? ""
            let headFirst = head.split(separator: " ").first.map { String($0).lowercased() } ?? ""
            guard actionVerbs.contains(tailFirst),
                  actionVerbs.contains(headFirst),
                  head.split(separator: " ").count >= 2,
                  tail.split(separator: " ").count >= 2
            else { continue }
            return [head] + clauses(of: tail)
        }
        return [line]
    }

    private static let cancellationCues = [
        "cancel", "cancelled", "canceled", "cancelling", "canceling",
        "call off", "called off", "calling off", "scrap", "scrapped"
    ]

    private static let negationPattern = try? NSRegularExpression(
        pattern: "\\b(do not|dont|don t|never|no)\\s+(schedule|book|plan|arrange|set up|meetings?|calls?|appointments?|plans?)\\b",
        options: []
    )

    /// "Do not schedule anything", "no meetings", "never book …".
    static func negatesScheduling(_ normalisedLine: String) -> Bool {
        guard let pattern = negationPattern else { return false }
        let ns = normalisedLine as NSString
        return pattern.firstMatch(in: normalisedLine, range: NSRange(location: 0, length: ns.length)) != nil
    }

    // MARK: - Classification

    /// Verbs that open a line the reader is telling themselves to do. Matched
    /// against the *first* word of the subject, so "call with alwaysON" is a
    /// task while "the call went well" is not.
    private static let actionVerbs: Set<String> = [
        "add", "apply", "arrange", "ask", "attend", "back", "book", "bring",
        "build", "buy", "cancel", "charge", "chase", "check", "clean", "clear",
        "collect", "complete", "confirm", "call", "cook", "deliver", "deposit",
        "download", "draft", "drop", "email", "enrol", "enroll", "export",
        "file", "fill", "finalise", "finalize", "find", "finish", "fix",
        "follow", "get", "give", "hand", "install", "invite", "join", "mail",
        "make", "message", "move", "order", "organise", "organize", "pack",
        "pay", "pick", "ping", "plan", "post", "practise", "practice",
        "prepare", "print", "publish", "pull", "push", "read", "record",
        "refill", "register", "remind", "renew", "repair", "replace", "reply",
        "report", "request", "reschedule", "reserve", "reset", "respond",
        "return", "review", "revise", "run", "schedule", "scan", "sell",
        "send", "set", "settle", "share", "ship", "sign", "sort", "start",
        "study", "submit", "sync", "take", "talk", "tell", "test", "text",
        "track", "transfer", "update", "upload", "verify", "wash", "watch",
        "water", "wrap", "write"
    ]

    /// Phrases that make a line a task wherever they appear in it.
    ///
    /// Matched on word boundaries, so "must" is a cue and "mustard" is not.
    private static let taskCues: [String] = [
        "need to", "needs to", "have to", "has to", "must", "should",
        "don't forget", "do not forget", "remember to", "remember that",
        "to-do", "todo", "action item", "follow up", "followup", "make sure",
        "chase up", "sort out", "deal with", "get this done", "by eod", "due",
        "deadline"
    ]

    /// Nouns that name something happening at a time rather than something to
    /// do. Deliberately narrow: "review" and "deadline" are things you do, so
    /// they are not here, and a bare "call" is a task unless it is a "call
    /// with" somebody.
    private static let eventCues: [String] = [
        "meeting", "meet", "meets", "meeting with", "standup", "stand-up",
        "stand up", "catch up", "catchup", "1:1", "one on one", "interview",
        "appointment", "appt", "lunch", "dinner", "breakfast", "brunch",
        "coffee", "drinks", "demo", "presentation", "webinar", "conference",
        "class", "lecture", "seminar", "workshop", "exam", "flight", "train",
        "party", "birthday", "anniversary", "wedding", "funeral", "doctor",
        "dentist", "clinic", "checkup", "check-up", "physio", "haircut",
        "session", "visit", "trip", "match", "game", "rehearsal", "concert",
        "gig", "movie", "film", "call with", "call w/", "sync with",
        "chat with", "speak with"
    ]

    /// A line reduced to lowercase words separated and surrounded by single
    /// spaces, so a cue can be looked for on word boundaries.
    ///
    /// The previous approach — plain substring matching, with a trailing
    /// space stuck on "meet " to keep it from matching "meeting" — could not
    /// see a cue that ended the line. "12 PM tomorrow meet" contains "meet"
    /// and does not contain "meet ", which is why it reached the reader as
    /// nothing at all.
    private static func normalised(_ text: String) -> String {
        " " + text
            .lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .joined(separator: " ") + " "
    }

    private static func contains(_ cue: String, in normalisedLine: String) -> Bool {
        normalisedLine.contains(normalised(cue))
    }

    /// Longest a line can be and still be read as a to-do purely because it
    /// opens with a verb.
    ///
    /// This is the guard that keeps a page of prose from becoming a task
    /// list. "Take the 7am train and you'll be there before the others have
    /// finished breakfast" opens with an action verb and is not a task; a
    /// to-do written by hand is short, because the whole point of writing one
    /// down is not writing a paragraph. An explicit cue — a bullet, "need
    /// to", "don't forget" — still counts at any length, because there the
    /// reader has said so outright.
    private static let maxImperativeWords = 12

    private static func looksLikeTask(
        subject: String,
        line: String,
        hadListMarker: Bool
    ) -> Bool {
        // A question is a thought, not an instruction.
        if subject.hasSuffix("?") { return false }
        if hadListMarker { return true }
        if taskCues.contains(where: { contains($0, in: line) }) { return true }

        let words = subject
            .lowercased()
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard let first = words.first, words.count <= maxImperativeWords else { return false }
        return actionVerbs.contains(String(first).trimmingCharacters(in: .punctuationCharacters))
    }

    private static func looksLikeEvent(
        line: String,
        hasTime: Bool,
        subject: String,
        isTask: Bool
    ) -> Bool {
        if eventCues.contains(where: { contains($0, in: line) }) { return true }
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

    // MARK: - Repairing what recognition nearly got right

    /// The words a date detector cannot be flexible about.
    ///
    /// Everything else in a line can be misread and the line still works: a
    /// mangled name is a mangled title, which is a cosmetic problem. A mangled
    /// *date word* is a silent failure — "friday" read as "frdday" produces a
    /// task with no due date at all, and "12 Aug" read as "12 Cug" produces an
    /// appointment on entirely the wrong day.
    private static let dateVocabulary: [String] = [
        "today", "tonight", "tomorrow", "yesterday", "week", "weekend", "month",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "mon", "tue", "tues", "wed", "thu", "thur", "thurs", "fri", "sat", "sun",
        "january", "february", "march", "april", "may", "june", "july",
        "august", "september", "october", "november", "december",
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
        "noon", "midnight", "midday", "morning", "afternoon", "evening", "night",
        // Not dates, but the words that decide what a dated line *is*. A
        // misread "deadlone" otherwise fails the language check and takes an
        // intact "03/04/2027" down with it.
        "deadline", "meeting", "appointment", "dentist", "doctor", "remind"
    ]

    /// Repairs date words that recognition nearly got right, and rejoins ones
    /// it split in half.
    ///
    /// Deliberately conservative, because a wrong repair is worse than none:
    ///
    ///   * a word is only replaced when it is *close* to a date word and not
    ///     already a date word itself
    ///   * how close depends on length — a long word can afford two wrong
    ///     letters, a short one cannot afford any unless a number is sitting
    ///     next to it, which is what a date looks like ("12 Cug")
    ///   * two adjacent fragments are only joined when the joined form is a
    ///     date word, so "tom orrow" becomes "tomorrow" while "on 2" does not
    ///     become anything
    static func repairDateWords(in line: String) -> String {
        repairDateWords(in: line, dictionary: WordChecker())
    }

    /// The same repair, given a dictionary to share.
    ///
    /// `UITextChecker` loads the system lexicon when it is created, and the
    /// public entry point above built one per *line*. A twelve-line note paid
    /// for twelve of them, and the catch-up pass that re-reads a whole
    /// notebook paid for one per line of every note in it. One per extraction
    /// is the right granularity: still a single thread, still never shared
    /// across actors, and no longer proportional to how much the reader wrote.
    static func repairDateWords(in line: String, dictionary: WordChecker) -> String {
        var tokens = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard !tokens.isEmpty else { return line }

        // Pass one: rejoin a date word that recognition broke in two.
        var joined: [String] = []
        var index = 0
        while index < tokens.count {
            if index + 1 < tokens.count,
               canJoin(tokens[index], tokens[index + 1], dictionary: dictionary),
               let repaired = closestDateWord(to: tokens[index] + tokens[index + 1], allowingDistance: 1),
               repaired.count >= minimumJoinedDateWord {
                joined.append(preservingTrailingPunctuation(of: tokens[index + 1], on: repaired))
                index += 2
                continue
            }
            joined.append(tokens[index])
            index += 1
        }
        tokens = joined

        // Pass two: repair a single word that is nearly a date word.
        for (position, token) in tokens.enumerated() {
            let bare = token.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            guard bare.count >= 3 else { continue }
            let lowered = bare.lowercased()
            // Already correct: leave it exactly as the reader wrote it.
            guard !dateVocabulary.contains(lowered) else { continue }

            // The decisive guard: a word the dictionary knows is a word the
            // reader meant. "frdday" is not English and is worth repairing to
            // "friday"; "the" and "deck" are English, sit one edit from "tue"
            // and "dec", and repairing them would rewrite the reader's own
            // sentence into a date that was never there.
            guard !dictionary.isRealWord(bare) else { continue }

            // A short token is only worth repairing when it sits beside a
            // number, which is the shape of a written date.
            let nextToNumber = [position - 1, position + 1]
                .filter { $0 >= 0 && $0 < tokens.count }
                .contains { tokens[$0].contains(where: \.isNumber) }
            let allowance = bare.count >= 7 ? 2 : (bare.count >= 5 ? 1 : (nextToNumber ? 1 : 0))
            guard allowance > 0 else { continue }

            if let repaired = closestDateWord(to: lowered, allowingDistance: allowance) {
                tokens[position] = preservingTrailingPunctuation(of: token, on: repaired)
            }
        }

        return tokens.joined(separator: " ")
    }

    // MARK: - Legibility

    /// Longest a lowercase token can be and still be taken on trust as a word
    /// the dictionary simply does not know.
    ///
    /// Names are the reason this exists at all — "Nidhi", "Priya", "Arjun" are
    /// not in any lexicon and never will be. They are also short. Recognition
    /// debris is long, because it is two or three words welded together.
    private static let unknownWordCeiling = 9

    /// Whether a line reads as language rather than as debris.
    ///
    /// This is the gap between "recognition returned nothing" and "recognition
    /// returned something". The first has been handled all along — an empty
    /// reading raises the "Not recognised" glyph and the writing stands. The
    /// second was not handled at all: Vision hands back a confident string for
    /// almost any mark, so "client meet on saturday" comes back as
    /// "clntmeetonday", and that string then became the note's title, the text
    /// of a task and the name of an event. The reader ends up with their own
    /// notebook showing them a word nobody wrote.
    ///
    /// What counts as reading: one token that the dictionary knows, or names a
    /// date, or carries a digit, or is short enough to be a name, or is
    /// capitalised the way a name is. One is enough — "clnt meet on satrday"
    /// is badly read but perfectly readable, and refusing it would throw away
    /// far more than it saved.
    ///
    /// Its limit, stated plainly: debris that happens to be capitalised, or
    /// short, passes. This catches the common shape — a long lowercase run
    /// with no word in it — and does not pretend to catch every case.
    static func looksLikeLanguage(_ line: String, dictionary: WordChecker) -> Bool {
        let tokens = line
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { $0.contains(where: \.isLetter) }
        guard !tokens.isEmpty else { return false }
        return tokens.contains { reads($0, dictionary: dictionary) }
    }

    private static func reads(_ token: String, dictionary: WordChecker) -> Bool {
        // A quantity or a date, not debris.
        if token.contains(where: \.isNumber) { return true }
        if dateVocabulary.contains(token.lowercased()) { return true }
        if dictionary.isRealWord(token) { return true }
        if token.count <= unknownWordCeiling { return true }
        // A long token the dictionary rejects is debris unless it is shaped
        // like a proper noun, which is the one kind of long word no lexicon
        // will ever contain.
        return token.first?.isUppercase ?? false
    }

    /// Shortest date word two fragments are allowed to be joined into.
    ///
    /// Rejoining is for a long word recognition tore in half — "tom orrow",
    /// "septem ber". A three-letter abbreviation is never the result of a
    /// tear; it is only ever reached by throwing away one of the two words
    /// the reader wrote, which is how "3 Nov" used to lose the 3rd.
    private static let minimumJoinedDateWord = 5

    /// Whether two adjacent fragments may be glued back into one date word.
    ///
    /// Every guard here exists because its absence produced a wrong date, not
    /// a missing one — which is the worse of the two failures, because the
    /// reader has no way to tell it happened:
    ///
    ///   * a fragment carrying a digit is a written date's *day*. "1 October"
    ///     is one edit from "october", and joining it silently deleted the
    ///     first of the month.
    ///   * two fragments that are both real English words are two real words.
    ///     "to pay" is one edit from "today", and joining it turned "remind me
    ///     to pay rent on 1 October" into a task due this morning.
    ///   * a fragment that is already a date word is not half of one.
    private static func canJoin(_ first: String, _ second: String, dictionary: WordChecker) -> Bool {
        let left = first.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        let right = second.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard !left.isEmpty, !right.isEmpty else { return false }
        guard !left.contains(where: \.isNumber), !right.contains(where: \.isNumber) else { return false }
        guard !dateVocabulary.contains(left.lowercased()),
              !dateVocabulary.contains(right.lowercased()) else { return false }
        // At least one half has to be something the language does not
        // recognise — that is what makes it the debris of a torn word.
        return !dictionary.isRealWord(left) || !dictionary.isRealWord(right)
    }

    /// The date word within `distance` edits of `candidate` — but only when
    /// exactly one date is that close.
    ///
    /// The "exactly one" is the whole point, and it used to be a claim this
    /// function made in its comment and not in its code. Scanning the
    /// vocabulary in order and keeping the first best match means a token
    /// sitting equidistant between two different dates is resolved by where
    /// those dates happen to sit in an array literal: "3 jxn" became 3
    /// January because "jan" is listed above "jun", and "3 san" became
    /// Saturday because "sat" is listed above "sun". Either could be what the
    /// reader wrote, and silently picking one produces the failure this whole
    /// file is built to avoid — not a missing date, but a confidently wrong
    /// one that looks exactly like a right one.
    ///
    /// So a genuine tie now repairs nothing, and the reader keeps the word
    /// they actually wrote.
    private static func closestDateWord(to candidate: String, allowingDistance distance: Int) -> String? {
        let lowered = candidate.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard lowered.count >= 3 else { return nil }

        var best: (word: String, distance: Int)?
        var isAmbiguous = false

        for word in dateVocabulary {
            // Comparing words of wildly different lengths wastes time and
            // invites nonsense matches.
            guard abs(word.count - lowered.count) <= distance else { continue }
            let edits = editDistance(lowered, word, limit: distance)
            guard edits <= distance else { continue }

            guard let current = best else {
                best = (word, edits)
                continue
            }
            if edits < current.distance {
                best = (word, edits)
                isAmbiguous = false
            } else if edits == current.distance, !namesTheSameDate(current.word, word) {
                isAmbiguous = true
            }
        }

        guard let best, !isAmbiguous else { return nil }
        return best.word
    }

    /// Whether two vocabulary words are two spellings of one date.
    ///
    /// Every abbreviation in the vocabulary is a prefix of the word it stands
    /// for — "thu"/"thur"/"thurs"/"thursday", "sep"/"sept"/"september" — so a
    /// tie between them is not an ambiguity to refuse; it is the same answer
    /// arrived at twice. "jan"/"jun" and "sat"/"sun" share no such prefix and
    /// stay ambiguous, which is exactly right.
    private static func namesTheSameDate(_ a: String, _ b: String) -> Bool {
        a.hasPrefix(b) || b.hasPrefix(a)
    }

    /// Levenshtein, abandoned as soon as it exceeds `limit`.
    private static func editDistance(_ a: String, _ b: String, limit: Int) -> Int {
        let first = Array(a)
        let second = Array(b)
        if abs(first.count - second.count) > limit { return limit + 1 }
        // An empty side has no inner loop to run, and `1...0` is a trap, not a
        // no-op. Callers guard against this today; the guard belongs here.
        if first.isEmpty { return second.count }
        if second.isEmpty { return first.count }

        var previous = Array(0...second.count)
        var current = [Int](repeating: 0, count: second.count + 1)
        for i in 1...max(first.count, 1) {
            guard i <= first.count else { break }
            current[0] = i
            var rowBest = current[0]
            for j in 1...second.count {
                current[j] = min(
                    previous[j] + 1,
                    current[j - 1] + 1,
                    previous[j - 1] + (first[i - 1] == second[j - 1] ? 0 : 1)
                )
                rowBest = min(rowBest, current[j])
            }
            if rowBest > limit { return limit + 1 }
            swap(&previous, &current)
        }
        return previous[second.count]
    }

    /// Asks the system dictionary whether a token is a real English word.
    ///
    /// `UITextChecker` is `Sendable`, so an instance may cross threads; what it
    /// must not be is *plentiful*, because creating one loads the system
    /// lexicon. `extract` makes exactly one and passes it down every line it
    /// reads.
    ///
    /// The SDK also marks it main-actor-isolated, as part of UIKit's blanket
    /// annotation rather than a threading requirement, and extraction runs off
    /// the main actor on purpose — it is downstream of ink and must never
    /// contend with the pen. That mismatch is the `[#ActorIsolatedCall]`
    /// warning on `isRealWord`, and it is one of the codebase's pre-existing
    /// Swift 6 items rather than anything specific to this pass.
    struct WordChecker {
        #if canImport(UIKit)
        private let checker = UITextChecker()
        #endif

        func isRealWord(_ token: String) -> Bool {
            #if canImport(UIKit)
            let text = token as NSString
            guard text.length > 0 else { return false }
            let misspelled = checker.rangeOfMisspelledWord(
                in: token,
                range: NSRange(location: 0, length: text.length),
                startingAt: 0,
                wrap: false,
                language: "en_US"
            )
            return misspelled.location == NSNotFound
            #else
            // Without a dictionary, fall back to leaving short words alone —
            // they are where the false repairs live.
            return token.count <= 4
            #endif
        }
    }

    /// Keeps the punctuation the reader wrote — "friday," stays comma'd.
    private static func preservingTrailingPunctuation(of original: String, on replacement: String) -> String {
        let trailing = original.drop { $0.isLetter || $0.isNumber }
        guard let suffix = original.last, !suffix.isLetter, !suffix.isNumber, !trailing.isEmpty else {
            return replacement
        }
        return replacement + String(suffix)
    }

    // MARK: - Dates

    private struct Schedule {
        let date: Date
        /// True when the writing named a clock time, not just a day.
        let hasTime: Bool
        /// The parts of the line the date occupied, removed from the subject.
        let ranges: [NSRange]
        /// Minutes, when the writing gave a range ("from 11 pm to 1 am").
        var durationMinutes: Int? = nil
    }

    private static func schedule(
        in line: String,
        detector: NSDataDetector,
        calendar: Calendar,
        now: Date
    ) -> Schedule? {
        let ns = line as NSString

        // "in 20 minutes", "in 2 hours": the data detector does not read a
        // relative offset at all, so without this the time the reader asked
        // for was silently dropped. Measured from `now`, the moment of reading.
        if let offset = relativeOffset(in: line) {
            return Schedule(
                date: now.addingTimeInterval(offset.seconds),
                hasTime: true,
                ranges: [expanded(offset.range, in: ns)]
            )
        }

        let matches = detector
            .matches(in: line, options: [], range: NSRange(location: 0, length: ns.length))
            .filter { $0.date != nil }
        guard !matches.isEmpty else { return nil }

        let scanned = normalised(line)
        let isReschedule = rescheduleCues.contains { contains($0, in: scanned) }

        var dayMatch: NSTextCheckingResult?
        var timeMatch: NSTextCheckingResult?
        var ranges: [NSRange] = []
        var resolved: [NSRange: Date] = [:]
        var rangeMinutes: Int?

        for match in matches {
            let fragment = ns.substring(with: match.range)
            let carriesDay = namesADay(fragment)
            let carriesTime = namesATime(fragment)
            guard carriesDay || carriesTime, var date = match.date else { continue }

            // The detector reads "before 15 October" as a span from now to the
            // 15th and reports its *start* — today. A deadline is the end.
            if match.duration > 0, deadlineWords.contains(where: { fragment.lowercased().hasPrefix($0) }) {
                date = date.addingTimeInterval(match.duration)
            } else if match.duration > 0, carriesTime {
                if isReschedule {
                    // "moved from 2 pm to 4 pm": the meeting is now at 4.
                    date = date.addingTimeInterval(match.duration)
                } else if rangeMinutes == nil {
                    // "from 11 pm to 1 am": a start and a real length.
                    rangeMinutes = Int(match.duration / 60)
                }
            }
            resolved[match.range] = date
            if carriesDay, dayMatch == nil { dayMatch = match }
            if carriesTime, timeMatch == nil { timeMatch = match }
            ranges.append(expanded(match.range, in: ns))
        }

        func date(of match: NSTextCheckingResult) -> Date? { resolved[match.range] ?? match.date }

        // "12 PM" on its own line is a time; "next week" is a day. Anything
        // the detector matched that reads as neither is left in the subject.
        switch (dayMatch, timeMatch) {
        case let (day?, time?) where day.range == time.range:
            guard let date = date(of: day) else { return nil }
            return Schedule(date: date, hasTime: true, ranges: ranges, durationMinutes: rangeMinutes)

        case let (day?, time?):
            guard let dayDate = date(of: day), let timeDate = date(of: time) else { return nil }
            let clock = calendar.dateComponents([.hour, .minute], from: timeDate)
            let merged = calendar.date(
                bySettingHour: clock.hour ?? allDayHour,
                minute: clock.minute ?? 0,
                second: 0,
                of: dayDate
            )
            return Schedule(date: merged ?? dayDate, hasTime: true, ranges: ranges, durationMinutes: rangeMinutes)

        case let (day?, nil):
            guard let dayDate = date(of: day) else { return nil }
            let normalised = calendar.date(
                bySettingHour: allDayHour, minute: 0, second: 0, of: dayDate
            )
            return Schedule(date: normalised ?? dayDate, hasTime: false, ranges: ranges)

        case let (nil, time?):
            guard let date = date(of: time) else { return nil }
            return Schedule(date: date, hasTime: true, ranges: ranges, durationMinutes: rangeMinutes)

        case (nil, nil):
            return nil
        }
    }

    /// Words that make a dated span a deadline: the date that matters is the
    /// end of it.
    private static let deadlineWords = ["before", "by", "until", "till", "no later than"]

    /// A meeting that moved. With two times on the line, the one it moved
    /// *to* is the one that counts.
    private static let rescheduleCues = [
        "moved", "move", "rescheduled", "reschedule", "pushed", "postponed",
        "shifted", "changed", "brought forward"
    ]

    private static let numberWords: [String: Double] = [
        "a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
        "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "fifteen": 15,
        "twenty": 20, "thirty": 30, "forty": 40, "forty-five": 45, "fortyfive": 45,
        "fifty": 50, "sixty": 60, "ninety": 90
    ]

    private static let relativePattern = try? NSRegularExpression(
        pattern: "\\bin\\s+(\\d{1,3}|a|an|one|two|three|four|five|six|seven|eight|nine|ten|fifteen|twenty|thirty|forty|forty-five|fifty|sixty|ninety|half an)\\s*(minutes?|mins?|hours?|hrs?|hour)\\b",
        options: [.caseInsensitive]
    )

    /// "in 20 minutes" → 1200 seconds and where it was written.
    static func relativeOffset(in line: String) -> (seconds: TimeInterval, range: NSRange)? {
        guard let pattern = relativePattern else { return nil }
        let ns = line as NSString
        guard let match = pattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        let amountText = ns.substring(with: match.range(at: 1)).lowercased()
        let unit = ns.substring(with: match.range(at: 2)).lowercased()
        let amount: Double
        if amountText == "half an" {
            amount = 0.5
        } else if let value = Double(amountText) ?? numberWords[amountText] {
            amount = value
        } else {
            return nil
        }
        let minutes = unit.hasPrefix("h") ? amount * 60 : amount
        guard minutes > 0, minutes <= 60 * 24 * 7 else { return nil }
        return (minutes * 60, match.range)
    }

    /// A date's range widened over the words that only made sense attached to
    /// it: the preposition before ("at 5 pm", "by Monday") and a possessive
    /// after ("tomorrow's"). Without this the subject kept "Call Rahul at" or
    /// "Cancel 's meeting".
    private static func expanded(_ range: NSRange, in ns: NSString) -> NSRange {
        var start = range.location
        var end = NSMaxRange(range)

        let before = ns.substring(to: start) as NSString
        if let preposition = try? NSRegularExpression(
            pattern: "\\b(at|on|by|before|until|till|from|for|in|this|next|due)\\s*$",
            options: [.caseInsensitive]
        ), let hit = preposition.firstMatch(in: before as String, range: NSRange(location: 0, length: before.length)) {
            start = hit.range.location
        }

        let after = ns.substring(from: end)
        for possessive in ["'s", "\u{2019}s"] where after.hasPrefix(possessive) {
            end += (possessive as NSString).length
        }
        return NSRange(location: start, length: end - start)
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

        // A separator left alone where a date used to be: "integration , but".
        text = text.replacingOccurrences(of: " ,", with: ",")
            .replacingOccurrences(of: " .", with: ".")
            .replacingOccurrences(of: " ;", with: ";")

        // Prepositions and separators the date left behind at either end.
        let edges = ["on", "at", "by", "before", "until", "from", "for", "in", "this", "next", "of", "to", "-", "–", "—", ",", ":", ";", "@", "·"]
        var didTrim = true
        while didTrim {
            didTrim = false
            // A sentence's full stop is not part of what the reader has to do.
            // "?" stays: a question is told apart from a task by it.
            text = text.trimmingCharacters(in: CharacterSet(charactersIn: " -–—,:;·@.!"))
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
