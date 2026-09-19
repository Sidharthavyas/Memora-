//
//  Haptics.swift
//  Memora
//
//  Subtle haptics for tool changes, snapping, contextual actions and
//  meaningful confirmations — and nothing else. Haptics that fire on every
//  interaction stop meaning anything.
//
//  Generators are prepared lazily and released when the app backgrounds, so
//  we never hold the Taptic Engine warm through a long writing session.
//

import UIKit

@MainActor
final class Haptics {

    static let shared = Haptics()

    private var light: UIImpactFeedbackGenerator?
    private var soft: UIImpactFeedbackGenerator?
    private var selection: UISelectionFeedbackGenerator?
    private var notification: UINotificationFeedbackGenerator?

    private init() {}

    /// Whether the device can actually do this. Haptics are absent on iPad
    /// hardware, so every call site must be decorative-only.
    private var isSupported: Bool {
        UIDevice.current.userInterfaceIdiom == .phone
    }

    /// Tool selection, swatch change, filter change.
    func selectionChanged() {
        guard isSupported else { return }
        if selection == nil { selection = UISelectionFeedbackGenerator() }
        selection?.selectionChanged()
    }

    /// A confirmed action: added to Calendar, reminder set.
    func confirm() {
        guard isSupported else { return }
        if notification == nil { notification = UINotificationFeedbackGenerator() }
        notification?.notificationOccurred(.success)
    }

    /// Something couldn't be done. Used sparingly; never for AI failure,
    /// because AI failure is not the user's problem.
    func warn() {
        guard isSupported else { return }
        if notification == nil { notification = UINotificationFeedbackGenerator() }
        notification?.notificationOccurred(.warning)
    }

    /// Ruler snap, lasso close, barrel-roll detent.
    func snap() {
        guard isSupported else { return }
        if light == nil { light = UIImpactFeedbackGenerator(style: .light) }
        light?.impactOccurred(intensity: 0.6)
    }

    /// A margin glyph appearing. Deliberately the faintest thing we have:
    /// the notebook noticing something must never interrupt writing.
    func whisper() {
        guard isSupported else { return }
        if soft == nil { soft = UIImpactFeedbackGenerator(style: .soft) }
        soft?.impactOccurred(intensity: 0.35)
    }

    func releaseGenerators() {
        light = nil; soft = nil; selection = nil; notification = nil
    }
}
