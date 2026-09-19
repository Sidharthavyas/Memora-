//
//  MemoraPage.swift
//  Memora
//
//  The scrolling page container every non-notebook screen uses.
//
//  Padding, transcribed from the approved design:
//      full    56 top · 64 trailing · 130 bottom · 116 leading
//      narrow  52 top · 32 trailing · 120 bottom ·  96 leading
//      phone   70 top · 24 both     · 118 bottom
//
//  The generous leading inset on iPad is what keeps the floating sidebar from
//  ever sitting on top of content — it is layout, not overlap.
//

import SwiftUI

struct MemoraPage<Content: View>: View {

    @ViewBuilder let content: Content

    @Environment(\.memoraAppearance) private var appearance
    @Environment(\.tokens) private var tokens

    private var insets: EdgeInsets {
        switch appearance.density {
        case .regular:
            return EdgeInsets(top: 56, leading: 116, bottom: 130, trailing: 64)
        case .narrow:
            return EdgeInsets(top: 52, leading: 96, bottom: 120, trailing: 32)
        case .phone:
            return EdgeInsets(top: 70, leading: 24, bottom: 118, trailing: 24)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(insets)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        // The shell paints the background and the ambient field once, behind
        // everything — but every screen here sits inside a NavigationStack,
        // which draws its own opaque system background on top of it. Repainting
        // the backdrop behind the page, *inside* the stack, is what gives the
        // glass something to pick up and saturate; without it every surface
        // refracts flat white and stops reading as glass.
        .background {
            ZStack {
                tokens.bg
                AmbientDepthField()
            }
            .ignoresSafeArea()
        }
    }
}
