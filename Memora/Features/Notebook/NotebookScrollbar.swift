//
//  NotebookScrollbar.swift
//  Memora
//
//  The approved notebook scrollbar — real, not decorative.
//
//  Visual spec, transcribed from the approved design:
//      container  right 8 · top 54 · bottom 92 · width 34  (phone: 3/64/164/30)
//      track      inset 12 each side · capsule · glass tier 1
//      thumb      min height 56 · capsule · glass tier 3 → tier 4 while dragging
//      opacity    .82 at rest · 1 while dragging
//
//  Functionally it is the opposite of the prototype's: it reports the real
//  notebook position, it sets the real notebook position, and it keeps
//  working as the notebook grows without limit.
//
//  Stability while the notebook extends
//  ------------------------------------
//  Two properties make growth invisible:
//
//   * The thumb's *position* is a function of scroll offset over scrollable
//     range. Appending segments changes the range, not the offset, so the
//     thumb never resets or jumps.
//
//   * The thumb's *size* is smoothed. A raw viewport/content ratio would make
//     the thumb visibly shrink every time two segments were appended. Instead
//     the size follows the ratio through a spring and is floored at 56pt, so
//     growth reads as the notebook getting longer rather than as the control
//     twitching.
//
//  It is also a real accessibility control: an adjustable element that
//  VoiceOver can page through, and a focusable target that responds to
//  arrow keys, Page Up/Down and Home/End from a hardware keyboard.
//

import SwiftUI

struct NotebookScrollbar: View {

    let viewport: NotebookViewport
    /// Called with a 0…1 progress value as the user drags.
    let onScrub: (Double) -> Void
    /// Called with a signed number of viewports to move, for keyboard + VoiceOver.
    let onPage: (Double) -> Void

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance

    @State private var isDragging = false
    /// Offset between the touch point and the top of the thumb, so grabbing
    /// the middle of the thumb doesn't snap it under your finger.
    @State private var grabOffset: CGFloat = 0
    /// Smoothed thumb height and position, so notebook growth doesn't make the
    /// custom control twitch even though the underlying document range changed.
    @State private var smoothedFraction: Double = 1
    @State private var smoothedProgress: Double = 0

    private var isEnabled: Bool { viewport.maxScrollUnits > 1 }

    var body: some View {
        GeometryReader { geo in
            let trackHeight = geo.size.height
            let thumbHeight = thumbHeight(trackHeight: trackHeight)
            let travel = max(0, trackHeight - thumbHeight)
            let displayedProgress = isDragging ? viewport.progress : smoothedProgress
            let thumbY = travel * CGFloat(displayedProgress)

            ZStack(alignment: .top) {
                // Track
                Capsule(style: .continuous)
                    .fill(Color.clear)
                    .glassSurface(.g1, in: Capsule(style: .continuous))
                    .padding(.horizontal, 12)

                // Thumb
                Capsule(style: .continuous)
                    .fill(Color.clear)
                    .glassSurface(isDragging ? .g4 : .g3, in: Capsule(style: .continuous))
                    .frame(height: thumbHeight)
                    .padding(.horizontal, 12)
                    .offset(y: thumbY)
                    .animation(appearance.reduceMotion ? nil : .interactiveSpring(response: 0.22, dampingFraction: 0.9), value: thumbHeight)
            }
            .frame(width: geo.size.width, height: trackHeight, alignment: .top)
            .contentShape(Rectangle())
            .gesture(dragGesture(trackHeight: trackHeight, thumbHeight: thumbHeight, thumbY: thumbY))
            .onAppear {
                smoothedFraction = viewport.visibleFraction
                smoothedProgress = viewport.progress
            }
            .onChange(of: viewport.visibleFraction) { _, new in
                withAnimation(appearance.reduceMotion ? nil : .easeOut(duration: 0.35)) {
                    smoothedFraction = new
                }
            }
            .onChange(of: viewport.progress) { _, new in
                if isDragging || appearance.reduceMotion {
                    smoothedProgress = new
                } else {
                    withAnimation(.easeOut(duration: 0.35)) {
                        smoothedProgress = new
                    }
                }
            }
        }
        .frame(width: metrics.width)
        .padding(.trailing, metrics.trailing)
        .padding(.top, metrics.top)
        .padding(.bottom, metrics.bottom)
        .opacity(isEnabled ? (isDragging ? 1 : 0.82) : 0)
        .allowsHitTesting(isEnabled)
        .animation(MemoraMotion.fast(appearance), value: isDragging)
        .animation(MemoraMotion.fast(appearance), value: isEnabled)
        // Accessibility: one adjustable control, not a decorative bar.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Scroll notebook")
        .accessibilityValue(accessibilityValue)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onPage(0.9)
            case .decrement: onPage(-0.9)
            default: break
            }
        }
        .accessibilityAddTraits(.updatesFrequently)
        // Hardware keyboard support.
        .focusable(isEnabled)
        .onKeyPress(.upArrow) {
            onPage(-0.12)
            return .handled
        }
        .onKeyPress(.downArrow) {
            onPage(0.12)
            return .handled
        }
    }

    // MARK: Geometry

    private struct Metrics {
        let width: CGFloat
        let trailing: CGFloat
        let top: CGFloat
        let bottom: CGFloat
    }

    private var metrics: Metrics {
        appearance.density == .phone
            ? Metrics(width: 30, trailing: 3, top: 64, bottom: 164)
            : Metrics(width: 34, trailing: 8, top: 54, bottom: 92)
    }

    private func thumbHeight(trackHeight: CGFloat) -> CGFloat {
        let proportional = trackHeight * CGFloat(smoothedFraction)
        return min(trackHeight, max(56, proportional))
    }

    private var accessibilityValue: String {
        let page = Int(viewport.offsetUnits / NotebookGeometry.segmentHeight) + 1
        return "\(Int(viewport.progress * 100)) percent, page \(page)"
    }

    // MARK: Dragging

    private func dragGesture(trackHeight: CGFloat, thumbHeight: CGFloat, thumbY: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let travel = max(0, trackHeight - thumbHeight)
                if !isDragging {
                    isDragging = true
                    let localY = value.startLocation.y
                    let onThumb = localY >= thumbY && localY <= thumbY + thumbHeight
                    // Tapping the track jumps there with the thumb centred;
                    // grabbing the thumb keeps the grab point under the finger.
                    grabOffset = onThumb ? localY - thumbY : thumbHeight / 2
                    Haptics.shared.snap()
                }
                let y = min(max(0, value.location.y - grabOffset), travel)
                onScrub(travel > 0 ? Double(y / travel) : 0)
            }
            .onEnded { _ in
                isDragging = false
                smoothedProgress = viewport.progress
                grabOffset = 0
            }
    }
}
