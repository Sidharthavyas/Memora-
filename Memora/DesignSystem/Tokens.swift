//
//  Tokens.swift
//  Memora
//
//  Semantic design tokens transcribed 1:1 from the approved Memora design.
//  Every value here has a direct counterpart in an approved CSS custom
//  property. Components must never hardcode a colour: they resolve through
//  `MemoraTokens`, which respects colour scheme + accessibility state.
//

import SwiftUI

// MARK: - Accessibility-aware appearance

/// The axes the approved design explicitly supports
/// (the `.dark`, `.rt`, `.ic`, `.rm` classes, plus the responsive glass tiers).
struct MemoraAppearance: Equatable, Sendable {
    var isDark: Bool = false
    /// Reduce Transparency — glass becomes a soft opaque material.
    var reduceTransparency: Bool = false
    /// Increase Contrast — the material thickens rather than disappearing.
    var increaseContrast: Bool = false
    /// Reduce Motion — durations collapse to ~0.
    var reduceMotion: Bool = false
    /// Compositing density. Narrow/phone layouts use cheaper blur radii,
    /// exactly as the approved design does.
    var density: Density = .regular

    enum Density: Equatable, Sendable {
        case regular   // iPad, full width
        case narrow    // Split View / medium width
        case phone     // iPhone
    }

    static let light = MemoraAppearance()
}

private struct MemoraAppearanceKey: EnvironmentKey {
    static let defaultValue = MemoraAppearance.light
}

extension EnvironmentValues {
    var memoraAppearance: MemoraAppearance {
        get { self[MemoraAppearanceKey.self] }
        set { self[MemoraAppearanceKey.self] = newValue }
    }
}

// MARK: - Tokens

/// Resolved design tokens for a given appearance.
///
/// Naming follows the approved design exactly so the two can be diffed:
///   bg / paper / paperEdge / rule / ink / ink2 / ink3 / ink4 / fill / fill2 / sep
///   g1 / g2 / g3 / g4 / text  (the five thicknesses of one glass material)
struct MemoraTokens {

    let appearance: MemoraAppearance

    init(_ appearance: MemoraAppearance) {
        self.appearance = appearance
    }

    private static let inkLight = Color(hex: 0x1D1D1F)
    private static let inkDark  = Color(hex: 0xF5F5F7)

    private var baseInk: Color { appearance.isDark ? Self.inkDark : Self.inkLight }

    // MARK: Accent

    /// --blue  #007AFF light · #0A84FF dark · #0062CC / #4CA6FF under Increase Contrast
    var blue: Color {
        if appearance.increaseContrast {
            return appearance.isDark ? Color(hex: 0x4CA6FF) : Color(hex: 0x0062CC)
        }
        return appearance.isDark ? Color(hex: 0x0A84FF) : Color(hex: 0x007AFF)
    }

    /// --blue-soft
    var blueSoft: Color {
        appearance.isDark ? Color(hex: 0x0A84FF, alpha: 0.18)
                          : Color(hex: 0x007AFF, alpha: 0.12)
    }

    // MARK: Surfaces

    /// --bg
    var bg: Color { appearance.isDark ? Color(hex: 0x0C0C0D) : Color(hex: 0xF2F0EC) }

    /// --paper — the writing surface. Never glass.
    ///
    /// Deliberately close to the app's own glass surfaces rather than the
    /// cream of an exercise book. The notebook should read as a page *in*
    /// Memora, not as a different app that happens to be installed.
    var paper: Color { appearance.isDark ? Color(hex: 0x16161A) : Color(hex: 0xFCFCFB) }

    /// --paper-edge
    var paperEdge: Color {
        appearance.isDark ? Color.white.opacity(0.07) : Self.inkLight.opacity(0.07)
    }

    /// --rule — the ruled lines printed on the paper
    /// Faint enough to guide handwriting without printing a grid over it.
    /// Increase Contrast still gets a line you can actually see.
    var rule: Color {
        if appearance.isDark {
            return Color.white.opacity(appearance.increaseContrast ? 0.12 : 0.045)
        }
        return Self.inkLight.opacity(appearance.increaseContrast ? 0.12 : 0.035)
    }

    // MARK: Ink

    /// --ink
    var ink: Color { baseInk }

    /// --ink-2
    var ink2: Color {
        let a: Double = appearance.increaseContrast
            ? (appearance.isDark ? 0.86 : 0.82)
            : (appearance.isDark ? 0.62 : 0.58)
        return baseInk.opacity(a)
    }

    /// --ink-3
    var ink3: Color {
        let a: Double = appearance.increaseContrast
            ? (appearance.isDark ? 0.68 : 0.62)
            : (appearance.isDark ? 0.38 : 0.34)
        return baseInk.opacity(a)
    }

    /// --ink-4
    var ink4: Color {
        let a: Double = appearance.increaseContrast
            ? (appearance.isDark ? 0.34 : 0.30)
            : (appearance.isDark ? 0.16 : 0.14)
        return baseInk.opacity(a)
    }

    /// --fill
    var fill: Color {
        appearance.isDark ? Color.white.opacity(0.07) : Self.inkLight.opacity(0.05)
    }

    /// --fill-2
    var fill2: Color {
        appearance.isDark ? Color.white.opacity(0.12) : Self.inkLight.opacity(0.09)
    }

    /// --sep
    var sep: Color {
        if appearance.increaseContrast {
            return appearance.isDark ? Color.white.opacity(0.30) : Self.inkLight.opacity(0.26)
        }
        return appearance.isDark ? Color.white.opacity(0.10) : Self.inkLight.opacity(0.09)
    }

    // MARK: Priority + status

    var red: Color    { appearance.isDark ? Color(hex: 0xFF453A) : Color(hex: 0xFF3B30) }
    var orange: Color { Color(hex: 0xFF9F0A) }
    var green: Color  { appearance.isDark ? Color(hex: 0x30D158) : Color(hex: 0x34C759) }

    // MARK: Glass tints — five thicknesses of one material

    /// Tint for a glass tier, honouring Reduce Transparency (opaque),
    /// Increase Contrast (thicker) and phone density (denser), exactly as
    /// the approved design does.
    func glassTint(_ tier: GlassTier) -> Color {
        if appearance.reduceTransparency {
            // Reduce Transparency outranks every other tier rule.
            if appearance.isDark {
                switch tier {
                case .g1:   return Color(hex: 0x202023)
                case .g2:   return Color(hex: 0x232326)
                case .g3:   return Color(hex: 0x26262A)
                case .g4:   return Color(hex: 0x2A2A2E)
                case .text: return Color(hex: 0x26262A)
                }
            }
            switch tier {
            case .g1:   return Color(hex: 0xF8F6F2)
            case .g2:   return Color(hex: 0xF7F5F1)
            case .g3:   return Color(hex: 0xF6F4F0)
            case .g4:   return Color(hex: 0xF4F2EE)
            case .text: return Color(hex: 0xF6F4F0)
            }
        }

        if appearance.increaseContrast {
            if appearance.isDark {
                switch tier {
                case .g1:   return Color(hex: 0x222226, alpha: 0.68)
                case .g2:   return Color(hex: 0x202024, alpha: 0.80)
                case .g3:   return Color(hex: 0x1E1E22, alpha: 0.88)
                case .g4:   return Color(hex: 0x1C1C20, alpha: 0.94)
                case .text: return Color(hex: 0x1E1E22, alpha: 0.90)
                }
            }
            switch tier {
            case .g1:   return Color(hex: 0xFDFCFA, alpha: 0.62)
            case .g2:   return Color(hex: 0xFDFCFA, alpha: 0.74)
            case .g3:   return Color(hex: 0xFDFCFA, alpha: 0.84)
            case .g4:   return Color(hex: 0xFDFCFA, alpha: 0.92)
            case .text: return Color(hex: 0xFDFCFA, alpha: 0.88)
            }
        }

        if appearance.isDark {
            if appearance.density == .phone {
                switch tier {
                case .g1:   return Color(hex: 0x2E2E32, alpha: 0.46)
                case .g2:   return Color(hex: 0x2C2C30, alpha: 0.58)
                case .g3:   return Color(hex: 0x2A2A2E, alpha: 0.70)
                case .g4:   return Color(hex: 0x28282C, alpha: 0.80)
                case .text: return Color(hex: 0x2A2A2E, alpha: 0.74)
                }
            }
            switch tier {
            case .g1:   return Color(hex: 0x323237, alpha: 0.20)
            case .g2:   return Color(hex: 0x303035, alpha: 0.28)
            case .g3:   return Color(hex: 0x2E2E33, alpha: 0.40)
            case .g4:   return Color(hex: 0x2C2C31, alpha: 0.54)
            case .text: return Color(hex: 0x2E2E33, alpha: 0.46)
            }
        }

        if appearance.density == .phone {
            switch tier {
            case .g1:   return Color(hex: 0xFCFBF8, alpha: 0.40)
            case .g2:   return Color(hex: 0xFCFBF8, alpha: 0.52)
            case .g3:   return Color(hex: 0xFCFBF8, alpha: 0.64)
            case .g4:   return Color(hex: 0xFCFBF8, alpha: 0.74)
            case .text: return Color(hex: 0xFCFBF8, alpha: 0.68)
            }
        }
        // Cool cast: the background is warm, so cool glass reads as a separate
        // material rather than a lighter patch of the same surface.
        switch tier {
        case .g1:   return Color(hex: 0xF6FAFF, alpha: 0.14)
        case .g2:   return Color(hex: 0xF6FAFF, alpha: 0.18)
        case .g3:   return Color(hex: 0xF6FAFF, alpha: 0.26)
        case .g4:   return Color(hex: 0xF8FAFF, alpha: 0.42)
        case .text: return Color(hex: 0xFAFBFE, alpha: 0.38)
        }
    }

    /// --glass-brd — hairline border, near-invisible; the rim light does the work.
    var glassBorder: Color {
        if appearance.reduceTransparency {
            return appearance.isDark ? Color.white.opacity(0.14) : Self.inkLight.opacity(0.10)
        }
        if appearance.increaseContrast {
            return appearance.isDark ? Color.white.opacity(0.50) : Self.inkLight.opacity(0.34)
        }
        return appearance.isDark ? Color.white.opacity(0.16) : Color.white.opacity(0.42)
    }

    /// --contour — faint dark contour separating light glass from a light background.
    var contour: Color {
        if appearance.reduceTransparency { return Self.inkLight.opacity(0.12) }
        return appearance.isDark ? Color.black.opacity(0.55) : Self.inkLight.opacity(0.085)
    }

    /// --bevel top edge, implying slab thickness.
    var bevelTop: Color {
        appearance.isDark ? Color.white.opacity(0.36) : Color.white.opacity(0.95)
    }

    /// --bevel inner ring.
    var bevelRing: Color {
        appearance.isDark ? Color.white.opacity(0.09) : Color.white.opacity(0.50)
    }

    /// --caustic — light that passed through the glass and pools at the bottom edge.
    var caustic: Color {
        appearance.isDark ? Color.white.opacity(0.20) : Color.white.opacity(0.98)
    }

    // MARK: Ambient depth field
    //
    // Almost invisible on its own, but it is what the glass picks up, saturates
    // and blurs. Without it, glass reads as flat white.

    struct AmbientBlob: Identifiable {
        let id = UUID()
        let color: Color
        let unitPoint: UnitPoint
        let relativeSize: CGSize
    }

    var ambientBlobs: [AmbientBlob] {
        let dim = appearance.increaseContrast ? 0.5 : 1.0
        if appearance.isDark {
            return [
                .init(color: Color(hex: 0x0A84FF, alpha: 0.30 * dim), unitPoint: UnitPoint(x: 0.06, y: -0.04), relativeSize: CGSize(width: 0.92, height: 0.76)),
                .init(color: Color(hex: 0xFF9500, alpha: 0.13 * dim), unitPoint: UnitPoint(x: 1.00, y: 0.08),  relativeSize: CGSize(width: 0.80, height: 0.68)),
                .init(color: Color(hex: 0x5E5CE6, alpha: 0.22 * dim), unitPoint: UnitPoint(x: 0.88, y: 0.96),  relativeSize: CGSize(width: 0.88, height: 0.80)),
                .init(color: Color(hex: 0x30D158, alpha: 0.07 * dim), unitPoint: UnitPoint(x: 0.22, y: 1.04),  relativeSize: CGSize(width: 1.04, height: 0.84)),
                .init(color: Color.black.opacity(0.30 * dim),         unitPoint: UnitPoint(x: 0.50, y: 0.42),  relativeSize: CGSize(width: 1.40, height: 1.10))
            ]
        }
        return [
            .init(color: Color(hex: 0x007AFF, alpha: 0.20 * dim), unitPoint: UnitPoint(x: 0.06, y: -0.04), relativeSize: CGSize(width: 0.92, height: 0.76)),
            .init(color: Color(hex: 0xFF9500, alpha: 0.12 * dim), unitPoint: UnitPoint(x: 1.00, y: 0.08),  relativeSize: CGSize(width: 0.80, height: 0.68)),
            .init(color: Color(hex: 0x5856D6, alpha: 0.13 * dim), unitPoint: UnitPoint(x: 0.88, y: 0.96),  relativeSize: CGSize(width: 0.88, height: 0.80)),
            .init(color: Color(hex: 0x34C759, alpha: 0.07 * dim), unitPoint: UnitPoint(x: 0.22, y: 1.04),  relativeSize: CGSize(width: 1.04, height: 0.84)),
            .init(color: Color.white.opacity(0.42 * dim),         unitPoint: UnitPoint(x: 0.50, y: 0.42),  relativeSize: CGSize(width: 1.40, height: 1.10))
        ]
    }

    // MARK: Geometry — concentric radii

    /// --r-out / --r-pad / --r-in
    static let radiusOuter: CGFloat = 26
    static let radiusPad: CGFloat = 6
    static var radiusInner: CGFloat { radiusOuter - radiusPad }

    // MARK: Paper elevation

    /// --paper-shadow
    var paperShadow: (color: Color, radius: CGFloat, y: CGFloat) {
        appearance.isDark ? (Color.black.opacity(0.35), 20, 10)
                          : (Self.inkLight.opacity(0.07), 20, 10)
    }
}

// MARK: - Elevation (--sh-1 … --sh-4)

enum MemoraElevation: Int {
    case s1 = 1, s2, s3, s4

    func layers(_ appearance: MemoraAppearance) -> [(color: Color, radius: CGFloat, y: CGFloat)] {
        let dark = appearance.isDark
        func c(_ light: Double, _ darkAlpha: Double) -> Color {
            dark ? Color.black.opacity(darkAlpha) : Color(hex: 0x1D1D1F, alpha: light)
        }
        switch self {
        case .s1:
            return [(c(0.05, 0.35), 1, 1), (c(0.10, 0.45), 4, 2), (c(0.12, 0.50), 10, 5)]
        case .s2:
            return [(c(0.06, 0.40), 2, 1), (c(0.14, 0.50), 9, 4), (c(0.18, 0.55), 24, 11)]
        case .s3:
            return [(c(0.07, 0.42), 2, 1), (c(0.16, 0.55), 14, 6), (c(0.22, 0.60), 40, 18)]
        case .s4:
            return [(c(0.08, 0.45), 3, 2), (c(0.20, 0.60), 24, 11), (c(0.28, 0.68), 60, 30)]
        }
    }
}

// MARK: - Motion

enum MemoraMotion {
    /// --dur .46s with the approved spring approximation cubic-bezier(.32,.72,0,1)
    static func spring(_ a: MemoraAppearance) -> Animation {
        a.reduceMotion ? .linear(duration: 0.001) : .spring(response: 0.46, dampingFraction: 0.84)
    }

    /// --dur-fast .28s
    static func fast(_ a: MemoraAppearance) -> Animation {
        a.reduceMotion ? .linear(duration: 0.001) : .spring(response: 0.28, dampingFraction: 0.86)
    }

    /// Restrained Apple-style view transition (0.35–0.5s).
    static func transition(_ a: MemoraAppearance) -> Animation {
        a.reduceMotion ? .linear(duration: 0.001) : .spring(response: 0.42, dampingFraction: 0.88)
    }
}

// MARK: - Color hex helper

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

// MARK: - Token access from the environment

private struct MemoraTokensKey: EnvironmentKey {
    static let defaultValue = MemoraTokens(.light)
}

extension EnvironmentValues {
    var tokens: MemoraTokens {
        get { self[MemoraTokensKey.self] }
        set { self[MemoraTokensKey.self] = newValue }
    }
}
