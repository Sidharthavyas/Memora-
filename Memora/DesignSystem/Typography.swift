//
//  Typography.swift
//  Memora
//
//  Apple's typography system, used as a system — not recreated.
//
//  The approved design's type scale is expressed as `Font.TextStyle` +
//  weight + tracking, so every size scales with Dynamic Type including the
//  accessibility sizes. The pixel values in the approved CSS are the *default*
//  (Large) rendering of these styles; they are not hardcoded here.
//
//      .t-large   38/1.06/680   →  .largeTitle,  bold-ish, -1.3 tracking
//      .t-title   27/1.12/640   →  .title,       semibold, -0.8
//      .t-title2  21/1.2 /620   →  .title3,      semibold, -0.45
//      .t-head    16     /600   →  .headline
//      .t-body    16/1.5 /400   →  .body
//      .t-foot    13/1.4 /450   →  .footnote,    ink-2
//      .eyebrow   11/620/+.72/uppercase
//

import SwiftUI

enum MemoraFont {
    static let large   = Font.system(.largeTitle, design: .default).weight(.bold)
    static let title   = Font.system(.title, design: .default).weight(.semibold)
    static let title2  = Font.system(.title3, design: .default).weight(.semibold)
    static let head    = Font.system(.headline, design: .default)
    static let body    = Font.system(.body, design: .default)
    static let callout = Font.system(.callout, design: .default)
    static let foot    = Font.system(.footnote, design: .default)
    static let caption = Font.system(.caption, design: .default)
    static let caption2 = Font.system(.caption2, design: .default)
    static let eyebrow = Font.system(.caption2, design: .default).weight(.semibold)

    /// The lede paragraph under a large title: 19/1.45/380, ink-2.
    static let lede = Font.system(.title3, design: .default).weight(.light)

    /// Body copy inside a block: 17/1.62/390.
    static let para = Font.system(.body, design: .default)

    /// Recognised-text panel: 16.5/1.72/390.
    static let ocr = Font.system(.body, design: .default)
}

// MARK: - Text style modifiers

extension View {
    func memoraLargeTitle() -> some View {
        font(MemoraFont.large).tracking(-1.3).lineSpacing(0)
    }

    func memoraTitle() -> some View {
        font(MemoraFont.title).tracking(-0.8)
    }

    func memoraTitle2() -> some View {
        font(MemoraFont.title2).tracking(-0.45)
    }

    func memoraHeadline() -> some View {
        font(MemoraFont.head).tracking(-0.3)
    }

    func memoraBody() -> some View {
        font(MemoraFont.body).tracking(-0.24)
    }

    /// `.para` — 17/1.62 body copy, generous leading, max 62ch measure.
    func memoraParagraph() -> some View {
        font(MemoraFont.para)
            .tracking(-0.30)
            .lineSpacing(6)
    }

    /// `.lede` — the calm sentence under a title.
    func memoraLede() -> some View {
        font(MemoraFont.lede).tracking(-0.40).lineSpacing(4)
    }

    /// `.ocr` — recognised text, set for sustained reading.
    func memoraRecognisedText() -> some View {
        font(MemoraFont.ocr).tracking(-0.28).lineSpacing(7)
    }
}

// MARK: - Eyebrow

/// `.eyebrow` — 11px / 620 / +0.72 tracking / uppercase / ink-3.
/// Used as the section label throughout Home, Timeline, Calendar and Note Detail.
struct Eyebrow: View {
    let text: String
    @Environment(\.tokens) private var tokens

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(MemoraFont.eyebrow)
            .tracking(0.72)
            .foregroundStyle(tokens.ink3)
            .accessibilityAddTraits(.isHeader)
    }
}

/// `.grouptitle` — the uppercase label above a settings group.
struct GroupTitle: View {
    let text: String
    @Environment(\.tokens) private var tokens

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(MemoraFont.caption)
            .fontWeight(.semibold)
            .tracking(0.6)
            .foregroundStyle(tokens.ink3)
            .padding(.leading, 4)
            .padding(.bottom, 10)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Measure

extension View {
    /// Caps a text block to a comfortable measure, as the approved design does
    /// with `max-width: 62ch` / `42ch` / `34ch`. Expressed in points at the
    /// default text size and allowed to grow with Dynamic Type.
    func measure(_ characters: CGFloat, scale: CGFloat = 1) -> some View {
        frame(maxWidth: characters * 8.6 * scale, alignment: .leading)
    }
}
