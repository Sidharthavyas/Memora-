import SwiftUI

/// Native counterpart of the approved HTML typing format bar. Menus are used
/// deliberately: browser popups map to native SwiftUI menus on iPadOS.
struct TypingFormatBar: View {
    @Bindable var toolState: NotebookToolState
    @Environment(\.tokens) private var tokens

    var body: some View {
        HStack(spacing: 5) {
            Menu {
                ForEach(TypedTextStyle.Family.allCases) { family in
                    Button {
                        update { $0.family = family }
                    } label: {
                        if toolState.typingStyle.family == family {
                            Label(family.title, systemImage: "checkmark")
                        } else {
                            Text(family.title)
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(toolState.typingStyle.family.title)
                        .font(MemoraFont.caption)
                        .fontWeight(.semibold)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(tokens.ink3)
                }
                .frame(width: 148, height: 36)
                .foregroundStyle(tokens.ink)
                .glassSurface(.g1, cornerRadius: 12, interactive: true)
            }

            Menu {
                ForEach(TypedTextStyle.availableSizes, id: \.self) { size in
                    Button {
                        update { $0.size = size }
                    } label: {
                        if toolState.typingStyle.size == size {
                            Label("\(Int(size))", systemImage: "checkmark")
                        } else {
                            Text("\(Int(size))")
                        }
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    Text("\(Int(toolState.typingStyle.size))")
                        .font(MemoraFont.caption)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(tokens.ink3)
                }
                .frame(width: 68, height: 36)
                .foregroundStyle(tokens.ink)
                .glassSurface(.g1, cornerRadius: 12, interactive: true)
            }

            formatButton("B", selected: toolState.typingStyle.bold) { update { $0.bold.toggle() } }
                .fontWeight(.bold)
            formatButton("I", selected: toolState.typingStyle.italic) { update { $0.italic.toggle() } }
                .italic()
            formatButton("U", selected: toolState.typingStyle.underline) { update { $0.underline.toggle() } }
                .underline()
        }
        .padding(6)
        .glassSurface(.g3, cornerRadius: 18, interactive: true)
        .accessibilityLabel("Typing format")
    }

    private func formatButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 36, height: 36)
                .foregroundStyle(selected ? Color.white : tokens.ink2)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tokens.blue)
                    }
                }
        }
        .buttonStyle(ToolButtonStyle())
    }

    private func update(_ body: (inout TypedTextStyle) -> Void) {
        var style = toolState.typingStyle
        body(&style)
        toolState.typingStyle = style
        Haptics.shared.selectionChanged()
    }
}

struct ShapePalette: View {
    @Bindable var toolState: NotebookToolState
    @Environment(\.tokens) private var tokens

    var body: some View {
        HStack(spacing: 4) {
            ForEach(NotebookShapeKind.allCases) { shape in
                Button {
                    toolState.shapeKind = shape
                    Haptics.shared.selectionChanged()
                } label: {
                    Image(systemName: symbol(for: shape))
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 38, height: 36)
                        .foregroundStyle(toolState.shapeKind == shape ? Color.white : tokens.ink2)
                        .background {
                            if toolState.shapeKind == shape {
                                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tokens.blue)
                            }
                        }
                }
                .buttonStyle(ToolButtonStyle())
                .accessibilityLabel(shape.title)
            }
        }
        .padding(6)
        .glassSurface(.g3, cornerRadius: 18, interactive: true)
        .accessibilityLabel("Shape type")
    }

    private func symbol(for shape: NotebookShapeKind) -> String {
        switch shape {
        case .line: return "line.diagonal"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .arrow: return "arrow.right"
        }
    }
}
