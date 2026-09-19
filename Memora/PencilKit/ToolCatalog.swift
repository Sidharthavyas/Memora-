//
//  ToolCatalog.swift
//  Memora
//
//  The approved toolbar, mapped onto real PencilKit tools.
//
//  These are genuine `PKTool`s, not a custom drawing engine imitating them.
//  That matters for more than fidelity: PencilKit's inks carry Apple's own
//  pressure, tilt, velocity and barrel-roll response, they render on the
//  GPU with the low-latency path, and they get every improvement Apple ships
//  to handwriting without us touching this file.
//

import SwiftUI
import PencilKit

/// The tools shown in the approved floating toolbar, in order.
enum MemoraTool: String, CaseIterable, Identifiable, Sendable {
    case pen
    case pencil
    case fountain
    case marker
    case brush
    case highlighter
    case type
    case eraser
    case lasso
    case shapes
    case ruler

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pen:         return "Pen"
        case .pencil:      return "Pencil"
        case .fountain:    return "Fountain Pen"
        case .marker:      return "Marker"
        case .brush:       return "Brush"
        case .highlighter: return "Highlighter"
        case .type:        return "Type"
        case .eraser:      return "Eraser"
        case .lasso:       return "Lasso"
        case .shapes:      return "Shapes"
        case .ruler:       return "Ruler"
        }
    }

    var icon: MemoraIcon {
        switch self {
        case .pen:         return .pen
        case .pencil:      return .pencil
        case .fountain:    return .fountain
        case .marker:      return .marker
        case .brush:       return .brush
        case .highlighter: return .highlighter
        case .type:        return .text
        case .eraser:      return .eraser
        case .lasso:       return .lasso
        case .shapes:      return .shapes
        case .ruler:       return .ruler
        }
    }

    /// Tools hidden first when the toolbar is compressed (the approved `.opt` class).
    var isOptional: Bool {
        switch self {
        case .fountain, .marker, .brush, .lasso, .shapes, .ruler: return true
        default: return false
        }
    }

    /// True for tools that put ink on the page (and so take a colour and size).
    var isInking: Bool {
        switch self {
        case .pen, .pencil, .fountain, .marker, .brush, .highlighter: return true
        default: return false
        }
    }

    /// True for chisel-tipped tools, which respond to barrel roll.
    var isChiselTipped: Bool {
        self == .fountain || self == .marker || self == .highlighter
    }
}

/// The approved ink palette.
enum InkPalette {
    static let colors: [Color] = [
        Color(hex: 0x1D1D1F),   // ink — follows the page in dark mode
        Color(hex: 0x007AFF),   // blue
        Color(hex: 0xFF3B30),   // red
        Color(hex: 0xFF9F0A),   // orange
        Color(hex: 0xFFD60A),   // yellow
        Color(hex: 0x34C759),   // green
        Color(hex: 0xAF52DE)    // purple
    ]

    /// Index 0 is "the colour of the page's ink" and inverts with the theme,
    /// exactly as the approved design's synthesised handwriting does.
    static func uiColor(at index: Int, isDark: Bool) -> UIColor {
        if index == 0 {
            return isDark ? UIColor(Color(hex: 0xF2F2F4)) : UIColor(Color(hex: 0x1D1D1F))
        }
        let clamped = min(max(index, 0), colors.count - 1)
        return UIColor(colors[clamped])
    }
}

/// The three size steps in the approved toolbar.
enum InkSize: Int, CaseIterable, Identifiable, Sendable {
    case fine = 1, regular = 2, broad = 3

    var id: Int { rawValue }

    /// Multiplier, transcribed from the approved SIZES map.
    var multiplier: CGFloat {
        switch self {
        case .fine:    return 0.62
        case .regular: return 1.0
        case .broad:   return 1.7
        }
    }

    /// Indicator bar height in the toolbar.
    var indicatorHeight: CGFloat {
        switch self {
        case .fine: return 2
        case .regular: return 4
        case .broad: return 7
        }
    }
}

/// Resolves a Memora tool selection into a concrete PencilKit tool.
struct ToolResolver {

    var tool: MemoraTool
    var colorIndex: Int
    var size: InkSize
    var isDark: Bool

    /// Base widths in notebook units, transcribed from the approved TOOLS map.
    /// Notebook units, not points — the paper has a fixed logical width, so a
    /// 3.6-unit pen is the same stroke on every device and at every zoom level.
    private var baseWidth: CGFloat {
        switch tool {
        case .pen:         return 3.6
        case .pencil:      return 3.2
        case .fountain:    return 4.4
        case .marker:      return 10
        case .brush:       return 12
        case .highlighter: return 26
        case .eraser:      return 24
        default:           return 3.6
        }
    }

    var resolvedWidth: CGFloat { baseWidth * size.multiplier }

    var resolvedColor: UIColor { color }

    /// Shape insertion uses the selected ink colour but commits geometry as
    /// deterministic PencilKit strokes rather than simulating a canvas layer.
    var shapeInk: PKInk { PKInk(.pen, color: color) }

    func resolve() -> PKTool {
        switch tool {
        case .eraser:
            // Vector erasing removes whole strokes and keeps the drawing small
            // and re-editable; bitmap erasing rasterises. For a notebook the
            // user will keep for years, vector is the right default.
            return PKEraserTool(.vector, width: resolvedWidth)

        case .lasso:
            return PKLassoTool()

        case .type, .shapes, .ruler:
            // Not inking tools. Type switches input mode, Shapes and Ruler are
            // modifiers on the active ink (see NotebookToolState).
            return PKInkingTool(inkType(for: .pen), color: color, width: baseWidth * size.multiplier)

        default:
            return PKInkingTool(inkType(for: tool), color: color, width: resolvedWidth)
        }
    }

    private var color: UIColor {
        var c = InkPalette.uiColor(at: colorIndex, isDark: isDark)
        if tool == .highlighter {
            // The approved highlighter is a translucent wash at .28 alpha.
            c = c.withAlphaComponent(0.28)
        } else if tool == .pencil {
            c = c.withAlphaComponent(0.75)
        }
        if isDark {
            // PencilKit keeps ink in a light-mode canonical form and adapts it
            // when the canvas renders dark, so a colour handed over as it
            // should *appear* in the dark comes back inverted: the near-white
            // page ink was being stored as near-white, then darkened to
            // near-black on a near-black page — ink that wrote invisibly.
            //
            // Converting dark→light here stores the counterpart that PencilKit
            // will adapt *into* the colour actually chosen. Every hue goes
            // through it, not just the page ink, so blue stays blue.
            c = PKInkingTool.convertColor(c, from: .dark, to: .light)
        }
        return c
    }

    private func inkType(for tool: MemoraTool) -> PKInk.InkType {
        switch tool {
        case .pencil:
            return .pencil
        case .fountain:
            if #available(iOS 17.0, *) { return .fountainPen }
            return .pen
        case .marker:
            // PencilKit's marker carries native chisel/barrel-roll rendering
            // on supported hardware/content versions.
            return .marker
        case .brush:
            if #available(iOS 17.0, *) { return .watercolor }
            return .marker
        case .highlighter:
            // PencilKit's marker *is* the translucent chisel highlighter.
            return .marker
        default:
            return .pen
        }
    }
}
