//
//  Icons.swift
//  Memora
//
//  The approved design draws its own single-stroke, SF-adjacent icon set at a
//  uniform 1.7pt stroke weight. On iOS the correct native implementation of
//  that same intent is SF Symbols: identical optical sizing, automatic weight
//  matching to the surrounding text, Dynamic Type scaling, RTL mirroring,
//  variable-colour rendering and localisation — none of which a bundle of
//  hand-drawn paths would give us.
//
//  This is the mapping from the approved icon names to their SF Symbol
//  equivalents. Each choice is the closest match in stroke idiom and weight.
//

import SwiftUI

enum MemoraIcon: String {
    // Navigation
    case home       // .home
    case book       // .book
    case clock      // .clock
    case search     // .search
    case calendar   // .calendar
    case gear       // .gear

    // Tools
    case pen
    case pencil
    case fountain
    case marker
    case brush
    case highlighter
    case eraser
    case lasso
    case shapes
    case ruler
    case text
    case undo
    case redo

    // Chrome
    case check
    case chevron
    case back
    case expand
    case clear
    case share
    case sparkle
    case moon
    case layers
    case contrast
    case motion
    case bell
    case cloud
    case lock
    case tap
    case roll
    case hand
    case trackpad
    case trash
    case warning

    var systemName: String {
        switch self {
        case .home:        return "house"
        case .book:        return "book.closed"
        case .clock:       return "clock"
        case .search:      return "magnifyingglass"
        case .calendar:    return "calendar"
        case .gear:        return "gearshape"

        case .pen:         return "pencil.tip"
        case .pencil:      return "pencil"
        case .fountain:    return "pencil.and.scribble"
        case .marker:      return "paintbrush.pointed"
        case .brush:       return "paintbrush"
        case .highlighter: return "highlighter"
        case .eraser:      return "eraser"
        case .lasso:       return "lasso"
        case .shapes:      return "square.on.circle"
        case .ruler:       return "ruler"
        case .text:        return "textformat"
        case .undo:        return "arrow.uturn.backward"
        case .redo:        return "arrow.uturn.forward"

        case .check:       return "checkmark"
        case .chevron:     return "chevron.right"
        case .back:        return "chevron.left"
        case .expand:      return "arrow.up.left.and.arrow.down.right"
        case .clear:       return "xmark.circle.fill"
        case .share:       return "square.and.arrow.up"
        case .sparkle:     return "sparkles"
        case .moon:        return "moon"
        case .layers:      return "square.3.layers.3d"
        case .contrast:    return "circle.lefthalf.filled"
        case .motion:      return "figure.walk.motion"
        case .bell:        return "bell"
        case .cloud:       return "cloud"
        case .lock:        return "lock"
        case .tap:         return "hand.tap"
        case .roll:        return "rotate.3d"
        case .hand:        return "hand.raised"
        case .trackpad:    return "cursorarrow.motionlines"
        case .trash:       return "trash"
        case .warning:     return "exclamationmark.triangle"
        }
    }
}

/// Renders an approved icon at the design's uniform optical size.
struct Glyph: View {
    let icon: MemoraIcon
    var size: CGFloat = 20
    var weight: Font.Weight = .regular

    init(_ icon: MemoraIcon, size: CGFloat = 20, weight: Font.Weight = .regular) {
        self.icon = icon
        self.size = size
        self.weight = weight
    }

    var body: some View {
        Image(systemName: icon.systemName)
            .font(.system(size: size * 0.82, weight: weight))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
