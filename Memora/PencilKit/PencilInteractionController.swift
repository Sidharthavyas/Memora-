//
//  PencilInteractionController.swift
//  Memora
//
//  Apple Pencil as a first-class input system: double tap, squeeze, hover and
//  barrel roll. System-level gesture disabling always wins; once iPadOS
//  delivers a gesture, Memora applies the action chosen in its own Settings.
//

import UIKit
import PencilKit

@MainActor
final class PencilInteractionController: NSObject {

    private weak var hostView: UIView?
    var toolState: NotebookToolState
    var settings: AppSettings

    private(set) var hoverPoint: CGPoint?
    private(set) var hoverAltitude: CGFloat = .pi / 2
    private(set) var hoverRoll: CGFloat = 0

    var onHoverChange: ((CGPoint?, CGFloat, CGFloat) -> Void)?
    var onPalette: (() -> Void)?
    var onUndo: (() -> Void)?

    #if !targetEnvironment(macCatalyst)
    private var interaction: UIPencilInteraction?
    /// Attached to the notebook view so compatible Apple Pencil Pro hardware
    /// can receive tactile feedback for Pencil gestures.
    private var pencilFeedback: UISelectionFeedbackGenerator?
    #endif

    init(view: UIView, toolState: NotebookToolState, settings: AppSettings) {
        self.hostView = view
        self.toolState = toolState
        self.settings = settings
        super.init()
    }

    func install() {
        guard let hostView else { return }

        // No Apple Pencil exists on a Mac, and `UIPencilInteraction` is not
        // available to Catalyst at all. Hover still installs: a trackpad or
        // mouse pointer drives the same preview the Pencil does.
        #if !targetEnvironment(macCatalyst)
        let interaction = UIPencilInteraction(delegate: self)
        hostView.addInteraction(interaction)
        self.interaction = interaction
        let feedback = UISelectionFeedbackGenerator(view: hostView)
        feedback.prepare()
        pencilFeedback = feedback
        #endif

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        hover.delegate = self
        hostView.addGestureRecognizer(hover)
    }

    @objc private func handleHover(_ gesture: UIHoverGestureRecognizer) {
        guard let hostView else { return }
        switch gesture.state {
        case .began, .changed:
            let point = gesture.location(in: hostView)
            let altitude = gesture.altitudeAngle
            let roll = gesture.rollAngle
            hoverPoint = point
            hoverAltitude = altitude
            hoverRoll = roll
            if settings.barrelRollEnabled, toolState.tool.isChiselTipped {
                toolState.nibAngle = Double(roll)
            }
            if prefersHoverToolPreview {
                onHoverChange?(point, altitude, roll)
            } else {
                onHoverChange?(nil, altitude, roll)
            }
        default:
            hoverPoint = nil
            onHoverChange?(nil, hoverAltitude, hoverRoll)
        }
    }

    private func perform(_ action: AppSettings.PencilAction) {
        switch action {
        case .swap:
            toolState.swapTools()
        case .eraser:
            toolState.select(toolState.tool == .eraser ? toolState.previousTool : .eraser)
        case .palette:
            toolState.isChromeHidden = false
            onPalette?()
        case .undo:
            onUndo?()
        case .none:
            return
        }
        // Apple Pencil Pro tactile feedback. No such hardware on a Mac.
        #if !targetEnvironment(macCatalyst)
        pencilFeedback?.selectionChanged()
        pencilFeedback?.prepare()
        #endif
    }
}

extension PencilInteractionController {

    /// Whether a hovering input should paint the tool preview.
    ///
    /// On iPadOS this follows the system Apple Pencil preference. On a Mac the
    /// hovering input is a pointer, which is always visible and always wants
    /// the preview, so there is no preference to consult.
    var prefersHoverToolPreview: Bool {
        #if targetEnvironment(macCatalyst)
        return true
        #else
        return UIPencilInteraction.prefersHoverToolPreview
        #endif
    }
}

#if !targetEnvironment(macCatalyst)

extension PencilInteractionController: UIPencilInteractionDelegate {

    @available(iOS, introduced: 12.1, deprecated: 17.5)
    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        guard UIPencilInteraction.preferredTapAction != .ignore else { return }
        perform(settings.doubleTapAction)
    }

    @available(iOS 17.5, *)
    func pencilInteraction(
        _ interaction: UIPencilInteraction,
        didReceiveTap tap: UIPencilInteraction.Tap
    ) {
        guard UIPencilInteraction.preferredTapAction != .ignore else { return }
        perform(settings.doubleTapAction)
    }

    @available(iOS 17.5, *)
    func pencilInteraction(
        _ interaction: UIPencilInteraction,
        didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze
    ) {
        guard squeeze.phase == .ended,
              UIPencilInteraction.preferredSqueezeAction != .ignore else { return }
        perform(settings.squeezeAction)
    }
}

#endif

extension PencilInteractionController: UIGestureRecognizerDelegate {
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        true
    }
}
