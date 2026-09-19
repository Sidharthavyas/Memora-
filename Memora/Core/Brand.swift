//
//  Brand.swift
//  Memora
//
//  Every piece of brand identity in one place.
//
//  Renaming the app or replacing the mark is a change to this file plus the
//  asset catalogue. No feature code, no view, and no architectural decision
//  refers to "Memora" by name.
//

import SwiftUI

enum Brand {

    /// Display name. Read from the bundle so the Xcode target and the UI can
    /// never disagree, with a compiled default for previews and tests.
    static var appName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? "Memora"
    }

    static let tagline = "The notebook that remembers."

    /// The line on the Home screen, under the title.
    static let homeLede = "Everything you write is remembered."

    /// Shown at the foot of Settings.
    static var versionLine: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return "\(appName) \(v) · \(homeLede)"
    }

    /// Accent colour. Resolves through the design tokens rather than being a
    /// separate source of truth.
    static func accent(_ tokens: MemoraTokens) -> Color { tokens.blue }
}

/// The Memora mark: a single continuous handwritten stroke, drawn — not an
/// image asset — so it renders crisply at any size and can animate its own
/// drawing on the splash screen.
struct BrandMark: View {

    /// 0 → undrawn, 1 → fully drawn. Animate this for the splash.
    var progress: CGFloat = 1
    var lineWidth: CGFloat = 3.2

    @Environment(\.tokens) private var tokens

    var body: some View {
        GeometryReader { geo in
            let scale = min(geo.size.width / 150, geo.size.height / 64)
            markPath
                .trim(from: 0, to: progress)
                .stroke(
                    tokens.blue,
                    style: StrokeStyle(lineWidth: lineWidth / max(scale, 0.001), lineCap: .round, lineJoin: .round)
                )
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .aspectRatio(150.0 / 64.0, contentMode: .fit)
        .accessibilityHidden(true)
    }

    /// Transcribed directly from the approved mark's path data.
    private var markPath: Path {
        var p = Path()
        p.move(to: CGPoint(x: 8, y: 46))
        p.addCurve(to: CGPoint(x: 25, y: 12), control1: CGPoint(x: 14, y: 20), control2: CGPoint(x: 20, y: 12))
        p.addCurve(to: CGPoint(x: 35, y: 46), control1: CGPoint(x: 31, y: 12), control2: CGPoint(x: 29, y: 46))
        p.addCurve(to: CGPoint(x: 49, y: 14), control1: CGPoint(x: 41, y: 46), control2: CGPoint(x: 43, y: 14))
        p.addCurve(to: CGPoint(x: 60, y: 44), control1: CGPoint(x: 55, y: 14), control2: CGPoint(x: 54, y: 44))
        p.addCurve(to: CGPoint(x: 75, y: 18), control1: CGPoint(x: 66, y: 44), control2: CGPoint(x: 69, y: 18))
        p.addCurve(to: CGPoint(x: 87, y: 40), control1: CGPoint(x: 81, y: 18), control2: CGPoint(x: 81, y: 40))
        p.addCurve(to: CGPoint(x: 102, y: 18), control1: CGPoint(x: 94, y: 40), control2: CGPoint(x: 97, y: 26))
        p.addCurve(to: CGPoint(x: 114, y: 10), control1: CGPoint(x: 106, y: 12), control2: CGPoint(x: 110, y: 10))
        return p
    }
}
