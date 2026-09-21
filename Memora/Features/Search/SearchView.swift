//
//  SearchView.swift
//  Memora
//
//  Search across handwriting.
//
//  What is searched is the *recognised text* of the handwriting, plus the
//  things the notebook extracted from it — tasks, events, people, projects,
//  places. The handwriting itself is never modified by any of this.
//
//  Each result carries the note's real `UUID`. Tapping one opens that note,
//  and from there "Go to this note" scrolls the notebook to the exact ink the
//  snippet came from.
//
//  .searchfield — radius 20, tier 3 glass, tier 4 when focused, 46 tall.
//

import SwiftUI
import SwiftData

struct SearchView: View {

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance
    @Environment(\.navigator) private var navigator

    @Query(sort: \Note.updatedAt, order: .reverse) private var notes: [Note]

    @State private var query = ""
    @State private var scope: SearchScope = .all
    @State private var results: [SearchResult] = []
    @FocusState private var isFocused: Bool

    private let service = SearchService()

    var body: some View {
        MemoraPage {
            Eyebrow("Search").padding(.bottom, 12)

            Text("Find anything you wrote")
                .memoraTitle()
                .foregroundStyle(tokens.ink)

            searchField
                .padding(.top, 24)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(SearchScope.allCases) { candidate in
                        FilterPill(
                            title: candidate.title,
                            isSelected: scope == candidate
                        ) {
                            scope = candidate
                            runSearch()
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .padding(.top, 16)
            .scrollClipDisabled()

            resultsSection
                .padding(.top, 30)
        }
        .onChange(of: query) { _, _ in runSearch() }
        .onChange(of: notes.count) { _, _ in runSearch() }
    }

    // MARK: Field

    private var searchField: some View {
        HStack(spacing: 11) {
            Glyph(.search, size: 17)
                .foregroundStyle(tokens.ink3)

            TextField("", text: $query, prompt: Text("Search your handwriting").foregroundStyle(tokens.ink3))
                .font(MemoraFont.body)
                .foregroundStyle(tokens.ink)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()

            if !query.isEmpty {
                Button {
                    query = ""
                    results = []
                } label: {
                    Glyph(.clear, size: 17).foregroundStyle(tokens.ink3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 46)
        .frame(maxWidth: 520)
        .glassSurface(isFocused ? .g4 : .g3, cornerRadius: 20, interactive: true)
        .animation(MemoraMotion.fast(appearance), value: isFocused)
        .accessibilityLabel("Search your handwriting")
    }

    // MARK: Results

    @ViewBuilder
    private var resultsSection: some View {
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            if notes.isEmpty {
                EmptyStateView(
                    icon: .search,
                    title: "Nothing to search yet",
                    message: "Once you've written a few pages, everything in them becomes searchable — including the words you wrote by hand."
                )
            } else if scope == .all {
                Block(title: "Recent") {
                    VStack(spacing: 0) {
                        ForEach(Array(notes.prefix(6))) { note in
                            ResultRow(
                                title: note.title,
                                snippet: note.previewText,
                                when: note.updatedAt,
                                badge: nil
                            ) {
                                navigator.openNote(note.id, from: .search)
                            }
                        }
                    }
                }
            } else if browsed.isEmpty {
                // A filter with nothing behind it says what would fill it,
                // the way every other empty state in Memora does.
                EmptyStateView(
                    icon: .search,
                    title: emptyScopeTitle,
                    message: emptyScopeMessage
                )
            } else {
                Block(title: scope.title) {
                    VStack(spacing: 0) {
                        ForEach(browsed) { result in
                            ResultRow(
                                title: result.title,
                                snippet: result.snippet,
                                when: result.when,
                                badge: nil
                            ) {
                                navigator.openNote(result.noteID, from: .search)
                            }
                        }
                    }
                }
            }
        } else if results.isEmpty {
            EmptyStateView(
                icon: .search,
                title: "No matches",
                message: "Nothing in your notebook matches “\(query)”. Handwriting that couldn't be read confidently won't match — the writing itself is still safe."
            )
        } else {
            Block(title: results.count == 1 ? "1 result" : "\(results.count) results") {
                VStack(spacing: 0) {
                    ForEach(results) { result in
                        ResultRow(
                            title: result.title,
                            snippet: result.snippet,
                            when: result.when,
                            badge: result.matchedIn == .handwriting ? nil : result.matchedIn.title
                        ) {
                            // The result knows the note. Not the title.
                            navigator.openNote(result.noteID, from: .search)
                        }
                    }
                }
            }
        }
    }

    /// What the selected filter holds, with nothing typed.
    ///
    /// Recomputed from the query rather than stored, so it follows notes
    /// appearing and tasks being ticked off without a second code path.
    private var browsed: [SearchResult] {
        service.browse(scope: scope, in: notes)
    }

    private var emptyScopeTitle: String {
        switch scope {
        case .tasks:  return "No tasks yet"
        case .events: return "No dates yet"
        case .people: return "No names yet"
        case .places: return "No places yet"
        default:      return "Nothing here yet"
        }
    }

    private var emptyScopeMessage: String {
        switch scope {
        case .tasks:  return "Write something that sounds like a job to do and it will show up here."
        case .events: return "Write a day or a time beside something and Memora will offer it here."
        case .people: return "Names Memora reads in your writing collect here."
        case .places: return "Places attached to your dates collect here."
        default:      return "Write a page and it becomes searchable, including the words you wrote by hand."
        }
    }

    private func runSearch() {
        results = service.search(query: query, in: notes, scope: scope)
    }
}

// MARK: - Result row

struct ResultRow: View {
    let title: String
    let snippet: String
    let when: Date
    let badge: String?
    let action: () -> Void

    @Environment(\.tokens) private var tokens

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(MemoraFont.callout)
                            .fontWeight(.medium)
                            .foregroundStyle(tokens.ink)
                        if let badge {
                            Chip(badge, accented: true)
                        }
                    }

                    if !snippet.isEmpty {
                        Text(snippet)
                            .font(MemoraFont.foot)
                            .foregroundStyle(tokens.ink2)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }

                    Text(when.memoraRelative)
                        .font(MemoraFont.caption2)
                        .foregroundStyle(tokens.ink3)
                }

                Spacer(minLength: 0)

                Glyph(.chevron, size: 14).foregroundStyle(tokens.ink4)
            }
            .padding(.vertical, 15)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                Rectangle().fill(tokens.sep).frame(height: 0.5)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityHint("Opens this note")
    }
}
