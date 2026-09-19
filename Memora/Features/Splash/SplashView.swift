//
//  SplashView.swift
//  Memora
//
//  The first second.
//
//  A mark, the name, the line. It holds only as long as the app genuinely
//  needs to open the store — it is not a timed delay pretending to be work.
//

import SwiftUI

struct SplashView: View {

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance

    @State private var hasAppeared = false

    var body: some View {
        ZStack {
            tokens.bg.ignoresSafeArea()
            AmbientDepthField()

            VStack(spacing: 20) {
                BrandMark(progress: hasAppeared ? 1 : 0)
                    .frame(width: 76, height: 76)

                VStack(spacing: 7) {
                    Text(Brand.appName)
                        .memoraTitle()
                        .foregroundStyle(tokens.ink)

                    Text(Brand.tagline)
                        .font(MemoraFont.callout)
                        .foregroundStyle(tokens.ink3)
                }
                .opacity(hasAppeared ? 1 : 0)
                .offset(y: hasAppeared || appearance.reduceMotion ? 0 : 8)
            }
        }
        .onAppear {
            withAnimation(appearance.reduceMotion ? .easeOut(duration: 0.2)
                                                  : .easeOut(duration: 0.9)) {
                hasAppeared = true
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(Brand.appName). \(Brand.tagline)")
    }
}
