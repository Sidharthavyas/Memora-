//
//  TypedTextStyle.swift
//  Memora
//
//  Formatting for the keyboard typing layer. Stored as primitive fields on a
//  notebook segment so it survives relaunch and remains CloudKit-friendly.
//

import Foundation
import UIKit

struct TypedTextStyle: Codable, Hashable, Sendable {
    enum Family: String, Codable, CaseIterable, Identifiable, Sendable {
        case system
        case sans
        case serif
        case classic
        case rounded
        case mono
        case hand

        var id: String { rawValue }

        var title: String {
            switch self {
            case .system: return "System"
            case .sans: return "Sans"
            case .serif: return "Serif"
            case .classic: return "Classic"
            case .rounded: return "Rounded"
            case .mono: return "Mono"
            case .hand: return "Hand"
            }
        }

        func font(size: CGFloat, bold: Bool, italic: Bool) -> UIFont {
            let base: UIFont
            switch self {
            case .system:
                base = .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            case .sans:
                base = UIFont(name: bold ? "HelveticaNeue-Medium" : "HelveticaNeue", size: size)
                    ?? .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            case .serif:
                base = UIFont(name: bold ? "Georgia-Bold" : "Georgia", size: size)
                    ?? .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            case .classic:
                base = UIFont(name: bold ? "Palatino-Bold" : "Palatino-Roman", size: size)
                    ?? .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            case .rounded:
                if let descriptor = UIFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
                    .fontDescriptor.withDesign(.rounded) {
                    base = UIFont(descriptor: descriptor, size: size)
                } else {
                    base = .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
                }
            case .mono:
                base = .monospacedSystemFont(ofSize: size, weight: bold ? .semibold : .regular)
            case .hand:
                base = UIFont(name: "Noteworthy", size: size)
                    ?? .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            }

            guard italic else { return base }
            let traits = base.fontDescriptor.symbolicTraits.union(.traitItalic)
            guard let descriptor = base.fontDescriptor.withSymbolicTraits(traits) else { return base }
            return UIFont(descriptor: descriptor, size: size)
        }
    }

    var family: Family = .system
    /// In notebook units, like everything else on the page — not screen
    /// points. The page is `NotebookGeometry.paperWidth` (1000) across and its
    /// ruled lines are `ruleHeight` (64) apart, so a size near 44 is what
    /// "writing on the line" actually measures. The previous default of 19 was
    /// under a third of a rule: at the phone's fit-to-width scale it resolved
    /// to about seven screen points, which is why changing the size, or
    /// switching on bold, italic or underline, appeared to do nothing at all.
    var size: Double = 44
    var bold: Bool = false
    var italic: Bool = false
    var underline: Bool = false

    static let `default` = TypedTextStyle()

    /// Stepped around one ruled line (44) so the middle of the range writes on
    /// the lines and the ends are a deliberate half-step and double-step.
    static let availableSizes: [Double] = [30, 36, 44, 52, 64, 80, 96]
}
