//
//  NotebookToolbar.swift
//  Memora
//
//  The approved floating Liquid Glass toolbar.
//
//  Layout, transcribed from the approved design:
//      bottom 20 (phone 88) · centred · padding 6 · radius 26 · tier 2 glass
//      tool button 44×44 (38 when compressed) · radius 16
//      selected: accent fill, white glyph
//      dividers 1×26 · size steps 30×36 · swatches 22 (19 compressed)
//
//  It hides while the pen is down and comes back after a pause, so it can
//  never sit between the user and the page they are writing on.
//

import SwiftUI

struct NotebookToolbar: View {

    @Bindable var toolState: NotebookToolState
    let canUndo: Bool
    let canRedo: Bool
    let onUndo: () -> Void
    let onRedo: () -> Void

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance
    @Environment(\.appSettings) private var settings
    @Environment(\.toastCenter) private var toast
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// Compressed layouts drop the optional tools, exactly as the approved
    /// `.slim` / `.phone` rules do — rather than squeezing everything smaller
    /// until nothing is tappable.
    private var isCompressed: Bool {
        appearance.density != .regular
    }

    private var visibleTools: [MemoraTool] {
        let order: [MemoraTool] = [
            .pen, .pencil, .fountain, .marker, .brush, .highlighter, .type, .eraser
        ]
        return isCompressed ? order.filter { !$0.isOptional } : order
    }

    private var modifierTools: [MemoraTool] {
        isCompressed ? [] : [.lasso, .shapes, .ruler]
    }

    private var buttonSize: CGFloat { isCompressed ? 38 : 44 }
    private var swatchSize: CGFloat { isCompressed ? 17 : 22 }
    /// Never a truncated palette. Cutting the compressed toolbar to three
    /// swatches made the other inks unreachable on a phone entirely, rather
    /// than merely tighter — there is no second place to pick a colour. The
    /// room comes from the swatches themselves and from the trackpad button,
    /// which an iPhone no longer shows.
    private var visibleSwatches: Int { InkPalette.colors.count }

    var body: some View {
        // `ViewThatFits` keeps the bar hugging its contents while they fit —
        // which is how it reads on an iPad — and hands over to a horizontal
        // scroller the moment they do not. Without it the HStack simply
        // overflowed the glass and clipped whatever sat at the ends: adding
        // one more ink swatch was enough to push the pen off the toolbar.
        // Anything added here from now on becomes scrollable rather than lost.
        ViewThatFits(in: .horizontal) {
            toolbarRow
            ScrollView(.horizontal, showsIndicators: false) {
                toolbarRow
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(MemoraTokens.radiusPad)
        .glassSurface(
            .g2,
            cornerRadius: MemoraTokens.radiusOuter,
            rim: .horizontal,
            interactive: true
        )
        .offset(y: toolState.isChromeHidden ? 110 : 0)
        .opacity(toolState.isChromeHidden ? 0 : 1)
        .animation(MemoraMotion.spring(appearance), value: toolState.isChromeHidden)
        .accessibilityLabel("Writing tools")
    }

    /// The row itself, so `ViewThatFits` can offer it both plain and scrolling.
    private var toolbarRow: some View {
        HStack(spacing: 2) {
            ForEach(visibleTools) { tool in
                toolButton(tool)
            }

            if !modifierTools.isEmpty {
                divider
                ForEach(modifierTools) { tool in
                    toolButton(tool)
                }
            }

            // Never dropped when the toolbar compresses: on a machine with no
            // Apple Pencil this is the control that decides whether the page
            // can be written on at all.
            trackpadButton

            divider

            if !isCompressed {
                sizeSteps
            }

            swatches

            divider

            actionButton(.undo, label: "Undo", enabled: canUndo, action: onUndo)
            if appearance.density != .phone {
                actionButton(.redo, label: "Redo", enabled: canRedo, action: onRedo)
            }
        }
    }

    // MARK: Trackpad writing

    /// Opens the page to the pointer and the fingertip.
    ///
    /// It lives in the toolbar rather than only in Settings because it is not
    /// a preference in the moment it is needed — it is the difference between
    /// a notebook you can write in and one you can only look at, and the
    /// person who needs it is holding a trackpad, not reading Settings.
    ///
    /// Hidden on a Mac, where the pointer already writes and the button would
    /// be a switch with nothing on the other side of it — and on an iPhone,
    /// where the page already takes the fingertip because no Pencil can be
    /// attached to fall back to.
    @ViewBuilder
    private var trackpadButton: some View {
        #if targetEnvironment(macCatalyst)
        EmptyView()
        #else
        if PencilAvailability.canAttachApplePencil {
            trackpadToggle
        }
        #endif
    }

    @ViewBuilder
    private var trackpadToggle: some View {
        let isOn = settings.trackpadWriting
        Button {
            settings.trackpadWriting.toggle()
            Haptics.shared.selectionChanged()
            toast.show(
                settings.trackpadWriting
                    ? "Trackpad writing on · drag to write, two fingers to scroll"
                    : "Trackpad writing off · Apple Pencil only"
            )
        } label: {
            Glyph(.trackpad, size: 20)
                .frame(width: buttonSize, height: buttonSize)
                .foregroundStyle(isOn ? Color.white : tokens.ink2)
                .background {
                    if isOn {
                        RoundedRectangle(cornerRadius: MemoraTokens.radiusInner - 4, style: .continuous)
                            .fill(tokens.blue)
                            .shadow(color: tokens.blue.opacity(0.5), radius: 5, y: 2)
                    }
                }
        }
        .buttonStyle(ToolButtonStyle())
        .accessibilityLabel("Write with the trackpad")
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityHint("Lets a trackpad, mouse or fingertip draw on the page")
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .help("Write with the trackpad")
    }

    // MARK: Pieces

    private var divider: some View {
        Rectangle()
            .fill(tokens.sep)
            .frame(width: 1, height: 26)
            .padding(.horizontal, 6)
            .accessibilityHidden(true)
    }

    private func toolButton(_ tool: MemoraTool) -> some View {
        let isSelected = isSelected(tool)
        return Button {
            toolState.select(tool)
        } label: {
            Glyph(tool.icon, size: 20)
                .frame(width: buttonSize, height: buttonSize)
                .foregroundStyle(isSelected ? Color.white : tokens.ink2)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: MemoraTokens.radiusInner - 4, style: .continuous)
                            .fill(tokens.blue)
                            .overlay(
                                RoundedRectangle(cornerRadius: MemoraTokens.radiusInner - 4, style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: [.white.opacity(0.34), .white.opacity(0.04), .clear],
                                            startPoint: .top, endPoint: .bottom
                                        )
                                    )
                            )
                            .shadow(color: tokens.blue.opacity(0.5), radius: 5, y: 2)
                    }
                }
        }
        .buttonStyle(ToolButtonStyle())
        .accessibilityLabel(tool.title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .help(tool.title)
    }

    private func isSelected(_ tool: MemoraTool) -> Bool {
        switch tool {
        case .ruler: return toolState.isRulerActive
        case .type:  return toolState.isTypingMode
        default:     return toolState.tool == tool && !toolState.isTypingMode
        }
    }

    private func actionButton(
        _ icon: MemoraIcon,
        label: String,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Glyph(icon, size: 20)
                .frame(width: buttonSize, height: buttonSize)
                .foregroundStyle(enabled ? tokens.ink2 : tokens.ink4)
        }
        .buttonStyle(ToolButtonStyle())
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    private var sizeSteps: some View {
        HStack(spacing: 2) {
            ForEach(InkSize.allCases) { step in
                Button {
                    toolState.size = step
                    Haptics.shared.selectionChanged()
                } label: {
                    Capsule()
                        .fill(toolState.size == step ? tokens.blue : tokens.ink3)
                        .frame(width: 14, height: step.indicatorHeight)
                        .frame(width: 30, height: 36)
                        .background {
                            if toolState.size == step {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.clear)
                                    .glassSurface(.g1, cornerRadius: 12)
                            }
                        }
                }
                .buttonStyle(ToolButtonStyle())
                .accessibilityLabel("\(step == .fine ? "Fine" : step == .regular ? "Regular" : "Broad") nib")
                .accessibilityAddTraits(toolState.size == step ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(.horizontal, 2)
    }

    private var swatches: some View {
        HStack(spacing: 3) {
            ForEach(0..<visibleSwatches, id: \.self) { index in
                Button {
                    toolState.colorIndex = index
                    Haptics.shared.selectionChanged()
                } label: {
                    Circle()
                        .fill(swatchColor(index))
                        .frame(width: swatchSize, height: swatchSize)
                        // A bead of glass over the ink colour, not a flat dot.
                        .overlay(
                            Circle().fill(
                                LinearGradient(
                                    colors: [.white.opacity(0.55), .clear, .black.opacity(0.14)],
                                    startPoint: .top, endPoint: .bottom
                                )
                            )
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    toolState.colorIndex == index ? tokens.ink : .clear,
                                    lineWidth: 1.8
                                )
                                .padding(-4)
                        )
                        .shadow(color: Color.black.opacity(0.22), radius: 1.5, y: 1)
                        .frame(width: swatchSize + 8, height: swatchSize + 8)
                }
                .buttonStyle(ToolButtonStyle())
                .accessibilityLabel(swatchName(index))
                .accessibilityAddTraits(toolState.colorIndex == index ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(.horizontal, 4)
    }

    private func swatchColor(_ index: Int) -> Color {
        index == 0 ? tokens.ink : InkPalette.colors[index]
    }

    private func swatchName(_ index: Int) -> String {
        ["Ink", "Blue", "Red", "Orange", "Green", "Purple"][min(index, 5)]
    }
}

/// The approved press behaviour: a tight scale-down, no ripple, no highlight.
struct ToolButtonStyle: ButtonStyle {
    @Environment(\.memoraAppearance) private var appearance

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !appearance.reduceMotion ? 0.9 : 1)
            .animation(MemoraMotion.fast(appearance), value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}
