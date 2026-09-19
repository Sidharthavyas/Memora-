//
//  RelatedNoteService.swift
//  Memora
//
//  Local related-note ranking. It uses persisted notebook facets only; no
//  network request is needed just to render Note Detail.
//

import Foundation

struct RelatedNoteService: Sendable {

    func related(to source: Note, among notes: [Note], limit: Int = 4) -> [Note] {
        let explicit = Set(source.relatedNoteIDs)
        let sourcePeople = Set(source.people.map(normalize))
        let sourceProjects = Set(source.projects.map(normalize))
        let sourceTopics = Set(source.topics.map(normalize))
        let sourceWords = significantWords(source.title + " " + (source.summary ?? ""))

        return notes
            .filter { $0.id != source.id }
            .compactMap { candidate -> (Note, Int)? in
                var score = explicit.contains(candidate.id) ? 100 : 0
                score += 10 * sourcePeople.intersection(Set(candidate.people.map(normalize))).count
                score += 8 * sourceProjects.intersection(Set(candidate.projects.map(normalize))).count
                score += 5 * sourceTopics.intersection(Set(candidate.topics.map(normalize))).count
                score += sourceWords.intersection(significantWords(candidate.title + " " + (candidate.summary ?? ""))).count
                guard score > 0 else { return nil }
                return (candidate, score)
            }
            .sorted {
                if $0.1 == $1.1 { return $0.0.updatedAt > $1.0.updatedAt }
                return $0.1 > $1.1
            }
            .prefix(max(0, limit))
            .map(\.0)
    }

    private func normalize(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func significantWords(_ value: String) -> Set<String> {
        let stop: Set<String> = ["the", "and", "for", "with", "from", "that", "this", "into", "about", "your", "you", "are", "was", "were"]
        let tokens = value.lowercased().split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { $0.count >= 4 && !stop.contains($0) }
        return Set(tokens)
    }
}
