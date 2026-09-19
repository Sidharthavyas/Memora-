//
//  GlassSurface.swift
//  Memora
//
//  Liquid Glass.
//
//  One material, five thicknesses. Every glass surface in the approved design
//  is built from the same stack, in this order:
//
//      backdrop refraction → tint → specular sheen → lit inner edge → diffused air
//
//  Implementation policy
//  ---------------------
//  * On OS versions that ship Apple's native Liquid Glass APIs we use them.
//    Native glass gives us real-time backdrop sampling, correct edge lensing,
//    morphing between concentric shapes and automatic accessibility handling —
//    none of which can be faithfully imitated with a static blur.
//  * On earlier OS versions we fall back to a hand-tuned recreation of the
//    approved material stack. It is deliberately *not* "just a blur": it
//    layers the tint, the specular sheen, the bevel, the caustic pooling at the
//    bottom edge, the angled glint and the diffused elevation described in the
//    approved design.
//
//  Hard rule from the approved design (the "no-glass zone"):
//  the paper is the one thing in Memora that is never glass. Nothing
//  translucent, blurred or tinted may sit on top of handwriting.
//

import SwiftUI

// MARK: - Tiers

/// The five thicknesses of the single Memora glass material.
enum GlassTier {
    /// Tier 1 — small controls, chips, pills. Barely there.
    case g1
    /// Tier 2 — floating toolbars and bars. Openly translucent.
    case g2
    /// Tier 3 — persistent navigation. Denser, so icons stay legible over anything.
    case g3
    /// Tier 4 — sheets, dialogs, modal surfaces. The thickest slab, highest above.
    case g4
    /// Reading-tuned thickness for any glass surface carrying sustained text.
    case text

    /// Blur radius for the fallback material, matching --fx-1 … --fx-4.
    func blurRadius(_ appearance: MemoraAppearance) -> CGFloat {
        let base: CGFloat
        switch self {
        case .g1:   base = 12
        case .g2:   base = 18
        case .g3:   base = 24
        case .g4:   base = 32
        case .text: base = 24
        }
        switch appearance.density {
        case .regular: return base
        case .narrow:  return base * 1.2
        case .phone:   return base * 1.05
        }
    }

    var elevation: MemoraElevation {
        switch self {
        case .g1:   return .s1
        case .g2:   return .s2
        case .g3:   return .s3
        case .g4:   return .s4
        case .text: return .s3
        }
    }

    /// SwiftUI material used as the refraction base in the fallback path.
    var material: Material {
        switch self {
        case .g1:   return .ultraThinMaterial
        case .g2:   return .thinMaterial
        case .g3:   return .regularMaterial
        case .g4:   return .thickMaterial
        case .text: return .regularMaterial
        }
    }

    /// Native Liquid Glass variant, where available.
    var prefersRegularGlass: Bool {
        switch self {
        case .g1, .g2: return false   // thinner, more transparent
        case .g3, .g4, .text: return true
        }
    }
}

// MARK: - The surface modifier

private struct GlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    let tier: GlassTier
    let shape: S
    /// Rim reflection along the long axis of the slab (the `::after` layer).
    let rimAxis: Axis?
    /// Interactive surfaces get native glass interactivity where supported.
    let isInteractive: Bool

    @Environment(\.memoraAppearance) private var appearance
    @Environment(\.tokens) private var tokens

    func body(content: Content) -> some View {
        if appearance.reduceTransparency {
            // Glass becomes a soft opaque material. Large surfaces go fully opaque.
            content
                .background(shape.fill(tokens.glassTint(tier)))
                .overlay(shape.strokeBorder(tokens.glassBorder, lineWidth: 0.5))
                .modifier(ElevationModifier(elevation: tier.elevation, shape: shape))
        } else {
            content
                .background { nativeOrFallback }
                .modifier(ElevationModifier(elevation: tier.elevation, shape: shape))
        }
    }

    @ViewBuilder
    private var nativeOrFallback: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            // Native Liquid Glass: real backdrop sampling and edge lensing,
            // plus the approved tint. The shine still goes on top of it —
            // Apple's material is deliberately restrained, and the sheen,
            // glint, bevel and caustic are what make this read as Memora's
            // glass rather than as a stock system panel.
            shape
                .fill(.clear)
                .glassEffect(
                    nativeGlass,
                    in: shape
                )
                .overlay { shine }
        } else {
            fallbackMaterial
        }
        #else
        fallbackMaterial
        #endif
    }

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private var nativeGlass: Glass {
        var glass: Glass = tier.prefersRegularGlass ? .regular : .clear
        glass = glass.tint(tokens.glassTint(tier))
        if isInteractive { glass = glass.interactive() }
        return glass
    }
    #endif

    /// Hand-tuned recreation of the approved material stack for pre-Liquid-Glass
    /// systems: a blurred material stands in for the backdrop refraction that
    /// native glass samples for real, then tint and the shared shine.
    private var fallbackMaterial: some View {
        shape
            .fill(tier.material)
            .overlay(shape.fill(tokens.glassTint(tier)))
            .overlay { shine }
            .compositingGroup()
    }

    /// Everything above the tint that makes glass read as glass.
    ///
    /// Painted bottom to top in the order the approved design layers them:
    /// specular sheen, angled glint, bevel implying thickness, caustic pooling
    /// at the bottom edge, contour, and the rim reflection along the slab.
    /// Both the native and the fallback path draw this, so one material reads
    /// the same on every OS version.
    private var shine: some View {
        ZStack {
            // --sheen: specular reflection painted on top of the tint
            shape.fill(
                LinearGradient(
                    stops: sheenStops,
                    startPoint: UnitPoint(x: 0.08, y: 0.0),
                    endPoint: UnitPoint(x: 0.92, y: 1.0)
                )
            )

            // --gloss: the angled glint across the face
            shape
                .fill(glossGradient)
                .blendMode(.plusLighter)
                .opacity(appearance.isDark ? 0.5 : 0.85)

            // --bevel: implies the slab has thickness
            shape.strokeBorder(tokens.bevelRing, lineWidth: 1.5)
            shape.strokeBorder(
                LinearGradient(
                    colors: [tokens.bevelTop, .clear],
                    startPoint: .top,
                    endPoint: .center
                ),
                lineWidth: 1.5
            )

            // --caustic: light pooling at the bottom edge
            shape
                .fill(
                    LinearGradient(
                        colors: [.clear, .clear, tokens.caustic.opacity(0.55)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .mask(
                    shape.fill(
                        LinearGradient(
                            colors: [.clear, .black],
                            startPoint: UnitPoint(x: 0.5, y: 0.82),
                            endPoint: .bottom
                        )
                    )
                )

            // --contour: separates light glass from a light background
            shape.strokeBorder(tokens.contour, lineWidth: 0.5)

            // ::after — vertical or horizontal rim reflection along the slab
            rimReflection
        }
        .allowsHitTesting(false)
    }

    private var sheenStops: [Gradient.Stop] {
        let peak: Double = appearance.isDark ? 0.16 : 0.50
        let tail: Double = appearance.isDark ? 0.09 : 0.28
        return [
            .init(color: .white.opacity(peak),        location: 0.00),
            .init(color: .white.opacity(peak * 0.20), location: 0.26),
            .init(color: .white.opacity(0),           location: 0.48),
            .init(color: .white.opacity(tail * 0.22), location: 0.74),
            .init(color: .white.opacity(tail),        location: 1.00)
        ]
    }

    private var glossGradient: LinearGradient {
        let a: Double = appearance.isDark ? 0.18 : 0.58
        return LinearGradient(
            stops: [
                .init(color: .white.opacity(0),        location: 0.18),
                .init(color: .white.opacity(a),        location: 0.37),
                .init(color: .white.opacity(a * 0.14), location: 0.47),
                .init(color: .white.opacity(a * 0.55), location: 0.54),
                .init(color: .white.opacity(0),        location: 0.67)
            ],
            startPoint: UnitPoint(x: 0.0, y: 0.25),
            endPoint: UnitPoint(x: 1.0, y: 0.75)
        )
    }

    @ViewBuilder
    private var rimReflection: some View {
        if let rimAxis {
            let lead: Double = appearance.isDark ? 0.08 : 0.34
            let trail: Double = appearance.isDark ? 0.04 : 0.16
            let gradient = LinearGradient(
                stops: [
                    .init(color: .white.opacity(lead),  location: 0.00),
                    .init(color: .white.opacity(0),     location: rimAxis == .horizontal ? 0.18 : 0.22),
                    .init(color: .white.opacity(0),     location: rimAxis == .horizontal ? 0.82 : 0.78),
                    .init(color: .white.opacity(trail), location: 1.00)
                ],
                startPoint: rimAxis == .horizontal ? .leading : .top,
                endPoint: rimAxis == .horizontal ? .trailing : .bottom
            )
            shape.fill(gradient).allowsHitTesting(false)
        }
    }
}

// MARK: - Diffused elevation

/// Diffused elevation — no hard edges, just displaced air.
private struct ElevationModifier<S: Shape>: ViewModifier {
    let elevation: MemoraElevation
    let shape: S
    @Environment(\.memoraAppearance) private var appearance

    func body(content: Content) -> some View {
        elevation.layers(appearance).reduce(AnyView(content)) { partial, layer in
            AnyView(partial.shadow(color: layer.color, radius: layer.radius, x: 0, y: layer.y))
        }
    }
}

// MARK: - Public API

extension View {
    /// Applies the Memora Liquid Glass material at the given thickness.
    ///
    /// - Parameters:
    ///   - tier: which of the five thicknesses to use.
    ///   - shape: the concentric shape the material fills.
    ///   - rim: optional rim reflection axis (the approved `::after` layer).
    ///   - interactive: opt into native glass interactivity for controls.
    func glassSurface<S: InsettableShape>(
        _ tier: GlassTier,
        in shape: S,
        rim: Axis? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(GlassSurfaceModifier(tier: tier, shape: shape, rimAxis: rim, isInteractive: interactive))
    }

    /// Convenience for the common continuous-rounded-rectangle case.
    func glassSurface(
        _ tier: GlassTier,
        cornerRadius: CGFloat,
        rim: Axis? = nil,
        interactive: Bool = false
    ) -> some View {
        glassSurface(
            tier,
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            rim: rim,
            interactive: interactive
        )
    }

    /// Capsule glass, used by chips, pills, markers and the toast.
    func glassCapsule(_ tier: GlassTier, interactive: Bool = false) -> some View {
        glassSurface(tier, in: Capsule(style: .continuous), interactive: interactive)
    }
}

// MARK: - Ambient depth field

/// The ambient field the glass refracts. Sits behind everything, above nothing.
struct AmbientDepthField: View {
    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // `ambientBlobs` is listed in the approved design's order, which
                // is CSS background order: first layer on top. A ZStack paints
                // the other way round, so reverse it. Without this the white
                // centre wash — meant to sit *under* the colour — covers them,
                // and the glass has nothing but white to pick up and saturate.
                ForEach(tokens.ambientBlobs.reversed()) { blob in
                    RadialGradient(
                        colors: [blob.color, blob.color.opacity(0)],
                        center: blob.unitPoint,
                        startRadius: 0,
                        endRadius: max(geo.size.width, geo.size.height)
                            * max(blob.relativeSize.width, blob.relativeSize.height) * 0.5
                    )
                }
            }
        }
        .allowsHitTesting(false)
        .opacity(appearance.reduceTransparency ? 0 : 1)
        .ignoresSafeArea()
    }
}
