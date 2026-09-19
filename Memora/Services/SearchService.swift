//
//  SearchService.swift
//  Memora
//
//  Local search across handwriting plus every persisted derived facet.
//  Every result carries the note's real UUID, never a title/index surrogate.
//

import Foundation

struct SearchResult: Identifiable, Hashable, Sendable {
    let noteID: UUID
    let title: String
    let snippet: String
    let when: Date
    let matchedIn: SearchScope
    let score: Int

    var id: UUID { noteID }
}

struct SearchService: Sendable {

    func search(query rawQuery: String, in notes: [Note], scope: SearchScope) -> [SearchResult] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let terms = query.split(separator: " ").map(String.init).filter { !$0.isEmpty }
        guard !terms.isEmpty else { return [] }

        return notes.compactMap { evaluate(note: $0, terms: terms, scope: scope) }
            .sorted { $0.score == $1.score ? $0.when > $1.when : $0.score > $1.score }
    }

    private func evaluate(note: Note, terms: [String], scope: SearchScope) -> SearchResult? {
        let title = note.title.lowercased()
        let body = note.recognisedText.lowercased()
        let summary = (note.summary ?? "").lowercased()
        let tasks = note.tasks ?? []
        let events = note.events ?? []
        let taskText = tasks.map { $0.text.lowercased() }
        let taskDates = tasks.compactMap(\.dueDate).flatMap(dateCorpus)
        let eventTitles = events.map { $0.title.lowercased() }
        let eventPlaces = events.compactMap { $0.location?.lowercased().nilIfEmpty }
        let eventDates = events.flatMap { dateCorpus($0.startDate) }
        let people = note.people.map { $0.lowercased() }
        let facets = (note.projects + note.topics + note.importantPoints).map { $0.lowercased() }
        let noteDates = dateCorpus(note.createdAt) + dateCorpus(note.updatedAt)

        var total = 0
        var winningScope: SearchScope = .handwriting

        for term in terms {
            var bestForTerm = 0
            var bestScope: SearchScope = .handwriting

            func consider(_ matched: Bool, score: Int, in hitScope: SearchScope) {
                guard matched, score > bestForTerm else { return }
                bestForTerm = score
                bestScope = hitScope
            }

            switch scope {
            case .all:
                consider(title.contains(term), score: 70, in: .handwriting)
                consider(body.contains(term), score: 45, in: .handwriting)
                consider(summary.contains(term), score: 30, in: .handwriting)
                consider(taskText.contains(where: { $0.contains(term) }), score: 55, in: .tasks)
                consider(taskDates.contains(where: { $0.contains(term) }), score: 42, in: .tasks)
                consider(eventTitles.contains(where: { $0.contains(term) }), score: 55, in: .events)
                consider(eventDates.contains(where: { $0.contains(term) }), score: 44, in: .events)
                consider(eventPlaces.contains(where: { $0.contains(term) }), score: 50, in: .places)
                consider(people.contains(where: { $0.contains(term) }), score: 60, in: .people)
                consider(facets.contains(where: { $0.contains(term) }), score: 28, in: .handwriting)
                consider(noteDates.contains(where: { $0.contains(term) }), score: 24, in: .handwriting)
            case .handwriting:
                consider(title.contains(term), score: 70, in: .handwriting)
                consider(body.contains(term), score: 45, in: .handwriting)
                consider(summary.contains(term), score: 30, in: .handwriting)
                consider(noteDates.contains(where: { $0.contains(term) }), score: 24, in: .handwriting)
            case .tasks:
                consider(taskText.contains(where: { $0.contains(term) }), score: 55, in: .tasks)
                consider(taskDates.contains(where: { $0.contains(term) }), score: 42, in: .tasks)
            case .events:
                consider(eventTitles.contains(where: { $0.contains(term) }), score: 55, in: .events)
                consider(eventDates.contains(where: { $0.contains(term) }), score: 44, in: .events)
                consider(eventPlaces.contains(where: { $0.contains(term) }), score: 40, in: .events)
            case .people:
                consider(people.contains(where: { $0.contains(term) }), score: 60, in: .people)
            case .places:
                consider(eventPlaces.contains(where: { $0.contains(term) }), score: 60, in: .places)
            }

            // AND semantics: every term must match inside the selected scope.
            guard bestForTerm > 0 else { return nil }
            total += bestForTerm
            winningScope = bestScope
        }

        return SearchResult(
            noteID: note.id,
            title: note.title,
            snippet: snippet(from: note, terms: terms, scope: winningScope),
            when: note.updatedAt,
            matchedIn: winningScope,
            score: total
        )
    }

    private func dateCorpus(_ date: Date) -> [String] {
        [
            date.formatted(.iso8601).lowercased(),
            date.formatted(.dateTime.year().month(.wide).day()).lowercased(),
            date.formatted(.dateTime.weekday(.wide).month(.wide).day()).lowercased(),
            date.formatted(.dateTime.month(.abbreviated).day()).lowercased(),
            date.formatted(.dateTime.hour().minute()).lowercased()
        ]
    }

    private func snippet(from note: Note, terms: [String], scope: SearchScope) -> String {
        if scope == .places,
           let place = (note.events ?? []).compactMap(\.location).first(where: { location in
               terms.contains(where: { location.lowercased().contains($0) })
           }) {
            return place
        }
        if scope == .tasks,
           let task = (note.tasks ?? []).first(where: { task in
               terms.contains(where: { task.text.lowercased().contains($0) })
           }) {
            return task.text
        }
        if scope == .events,
           let event = (note.events ?? []).first(where: { event in
               terms.contains(where: {
                   event.title.lowercased().contains($0) || (event.location?.lowercased().contains($0) ?? false)
               })
           }) {
            return event.location.map { "\(event.title) · \($0)" } ?? event.title
        }

        let source = note.recognisedText.isEmpty ? (note.summary ?? "") : note.recognisedText
        guard !source.isEmpty else { return note.previewText }
        let lower = source.lowercased()
        guard let term = terms.first(where: { lower.contains($0) }),
              let range = lower.range(of: term) else {
            return String(source.prefix(160))
        }
        let start = source.index(range.lowerBound, offsetBy: -60, limitedBy: source.startIndex) ?? source.startIndex
        let end = source.index(range.upperBound, offsetBy: 100, limitedBy: source.endIndex) ?? source.endIndex
        var text = String(source[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        if start != source.startIndex { text = "…" + text }
        if end != source.endIndex { text += "…" }
        return text
    }
}
