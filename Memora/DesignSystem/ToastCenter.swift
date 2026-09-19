//
//  ToastCenter.swift
//  Memora
//
//  The approved toast: a glass capsule at the top of the screen, gone in
//  a couple of seconds, never blocking anything.
//
//  Used only for confirmations of things the user just did — "Added to
//  Calendar", "Reminder set". Never for AI status, and never for errors the
//  user cannot act on.
//

import SwiftUI
import Observation

@MainActor
@Observable
final class ToastCenter {

    private(set) var message: String?
    private var dismissTask: _Concurrency.Task<Void, Never>?

    func show(_ message: String, duration: TimeInterval = 2.2) {
        self.message = message
        dismissTask?.cancel()
        dismissTask = _Concurrency.Task { [weak self] in
            try? await _Concurrency.Task.sleep(for: .seconds(duration))
            guard !_Concurrency.Task.isCancelled else { return }
            self?.message = nil
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        message = nil
    }
}

/// The toast surface. Positioned by the app shell so it floats above
/// everything including sheets' scrims.
struct ToastView: View {
    let message: String

    @Environment(\.tokens) private var tokens

    var body: some View {
        Text(message)
            .font(MemoraFont.foot)
            .fontWeight(.medium)
            .foregroundStyle(tokens.ink)
            .lineLimit(2)
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .glassCapsule(.g4)
            .accessibilityAddTraits(.isStaticText)
    }
}

extension View {
    /// Hosts the toast layer.
    func memoraToast(_ center: ToastCenter) -> some View {
        overlay(alignment: .top) {
            if let message = center.message {
                ToastView(message: message)
                    .padding(.top, 52)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(999)
                    .allowsHitTesting(false)
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: center.message)
    }
}
