//
//  NotebookToolState.swift
//  Memora
//
//  The state behind the approved floating toolbar.
//

import SwiftUI
import PencilKit
import Observation

@MainActor
@Observable
final class NotebookToolState {

    /// The tool the user last chose.
    var tool: MemoraTool = .pen {
        didSet {
            guard oldValue != tool else { return }
            if oldValue.isInking || oldValue == .eraser { previousTool = oldValue }
            Haptics.shared.selectionChanged()
        }
    }

    /// The tool Apple Pencil's double tap swaps back to.
    private(set) var previousTool: MemoraTool = .eraser

    var colorIndex: Int = 0
    var size: InkSize = .regular

    /// Ruler is a modifier on the active ink, not a tool that replaces it —
    /// which is how PencilKit models it and how Notes behaves.
    var isRulerActive: Bool = false

    /// "Only draw with Apple Pencil" in Settings. When on, fingers scroll and
    /// the Pencil writes, which is the right default on an iPad you also touch.
    var pencilOnlyDrawing: Bool = true

    /// "Write with the trackpad" — mirrors `AppSettings.trackpadWriting`, and
    /// is the control the notebook toolbar toggles.
    var trackpadWriting: Bool = false

    /// Keyboard typing mode from the approved toolbar's Type button.
    var isTypingMode: Bool = false

    /// Formatting for newly typed text and the active typed segment.
    var typingStyle: TypedTextStyle = .default

    /// Shape inserted by the Shapes tool. Shapes are committed as real
    /// PencilKit strokes so they remain editable/erasable with the rest of ink.
    var shapeKind: NotebookShapeKind = .line

    /// Chisel-nib rotation, driven by Apple Pencil Pro's barrel roll.
    var nibAngle: Double = -0.35

    /// Interface hidden while writing (the approved immersive control).
    var isImmersive: Bool = false

    /// Chrome auto-hides while the pen is down and comes back after a pause.
    var isChromeHidden: Bool = false

    /// Whether input other than an Apple Pencil may lay down ink.
    ///
    /// On a Mac there is no Apple Pencil, so honouring "only Apple Pencil
    /// draws" would leave the canvas permanently unwritable — the setting would
    /// silently disable the whole app. The preference stays exactly as the
    /// reader left it for their iPad; it simply cannot apply here.
    ///
    /// Trackpad writing is the same argument made explicitly, for a machine
    /// that *could* have a Pencil but doesn't: it opens the canvas to the
    /// pointer and the fingertip without touching the Pencil preference, so
    /// turning it back off restores exactly the iPad behaviour the reader
    /// chose. PencilKit has one switch for every non-Pencil input, so this is
    /// necessarily fingers as well as the pointer.
    var allowsFingerDrawing: Bool {
        #if targetEnvironment(macCatalyst)
        return true
        #else
        // On an iPhone there is no Pencil to defer to, so honouring the Pencil
        // preference would hand back a canvas that no input on the device can
        // mark. The preference itself is left untouched, so an iPad signed
        // into the same account keeps the behaviour its reader chose.
        guard PencilAvailability.canAttachApplePencil else { return true }
        return trackpadWriting || !pencilOnlyDrawing
        #endif
    }

    /// Resolves the current selection into a real PencilKit tool.
    func resolvedTool(isDark: Bool) -> PKTool {
        ToolResolver(
            tool: tool == .type ? previousInkingTool : tool,
            colorIndex: colorIndex,
            size: size,
            isDark: isDark
        ).resolve()
    }

    private var previousInkingTool: MemoraTool {
        previousTool.isInking ? previousTool : .pen
    }

    /// Apple Pencil double tap: swap to the previous tool and back.
    func swapTools() {
        let from = tool
        tool = previousTool
        previousTool = from
    }

    func select(_ newTool: MemoraTool) {
        switch newTool {
        case .ruler:
            isRulerActive.toggle()
            Haptics.shared.snap()
        case .type:
            isTypingMode.toggle()
            if isTypingMode { tool = .type } else { tool = previousInkingTool }
            Haptics.shared.selectionChanged()
        case .shapes:
            if isTypingMode { isTypingMode = false }
            tool = .shapes
            Haptics.shared.selectionChanged()
        default:
            if isTypingMode { isTypingMode = false }
            tool = newTool
        }
    }
}
