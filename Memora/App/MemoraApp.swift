//
//  MemoraApp.swift
//  Memora
//
//  The entry point.
//
//  Responsibilities, deliberately few:
//    · build the SwiftData container once, at launch
//    · own the app environment
//    · resolve the appearance from settings + system + size class
//    · flush unsaved ink when the app leaves the foreground
//
//  Everything else belongs to a feature.
//

import SwiftUI
import SwiftData

@main
struct MemoraApp: App {

    @State private var environment: AppEnvironmentModel

    init() {
        // A local-store failure still creates an in-memory container so SwiftUI
        // can render a recovery screen, but RootView will not expose a writable
        // notebook in that state. New writing must never look saved when it is
        // only living in RAM.
        _environment = State(initialValue: AppEnvironmentModel())
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(environment)
                .modelContainer(environment.modelContainer)
                .environment(\.notebookEngine, environment.engine)
                .environment(\.toolState, environment.toolState)
                .environment(\.navigator, environment.navigator)
                .environment(\.appSettings, environment.settings)
                .environment(\.toastCenter, environment.toastCenter)
                .environment(\.notebookStore, environment.store)
                .environment(\.intelligence, environment.intelligence)
                .environment(\.calendarService, environment.calendarService)
                .environment(\.reminderService, environment.reminderService)
                .environment(\.notificationService, environment.notificationService)
                .environment(\.weatherStore, environment.weather)
        }
    }
}

// MARK: - Root
//
// Splash → Onboarding (first run only) → the app shell.

struct RootView: View {

    @Environment(AppEnvironmentModel.self) private var environment

    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase

    @State private var phase: Phase = .splash

    private enum Phase: Equatable {
        case splash, onboarding, ready
    }

    var body: some View {
        GeometryReader { geo in
            let appearance = resolveAppearance(width: geo.size.width)

            ZStack {
                switch phase {
                case .splash:
                    SplashView()
                case .onboarding:
                    OnboardingView {
                        environment.settings.hasCompletedOnboarding = true
                        advance(to: .ready)
                    }
                case .ready:
                    if PersistenceController.didFallBackToMemory {
                        StorageRecoveryView(message: PersistenceController.lastStoreError)
                    } else {
                        MainShellView()
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .environment(\.memoraAppearance, appearance)
            .environment(\.tokens, MemoraTokens(appearance))
            .preferredColorScheme(preferredColorScheme)
            .animation(MemoraMotion.transition(appearance), value: phase)
        }
        .ignoresSafeArea()
        .task {
            // The splash lasts exactly as long as opening the notebook takes.
            await environment.bootstrap()
            advance(to: environment.settings.hasCompletedOnboarding ? .ready : .onboarding)
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .background, .inactive:
                // Ink is written to disk before the app can be suspended.
                _Concurrency.Task { await environment.flush() }
            case .active:
                _Concurrency.Task { await environment.intelligence.connectivityRestored() }
            @unknown default:
                break
            }
        }
        .onChange(of: environment.settings.recogniseHandwriting) { _, enabled in
            _Concurrency.Task {
                await environment.engine.recognitionPreferenceChanged(isEnabled: enabled)
            }
        }
        .onChange(of: environment.settings.periodicSummaries) { _, enabled in
            _Concurrency.Task {
                await environment.intelligence.preferenceChanged(isEnabled: enabled)
            }
        }
    }

    private func advance(to next: Phase) {
        guard phase != next else { return }
        phase = next
    }

    private var preferredColorScheme: ColorScheme? {
        switch environment.settings.theme {
        case .system: return nil
        case .light:  return .light
        case .dark:   return .dark
        }
    }

    /// Density is derived from the *window* width, not the device. That is
    /// what makes Split View, Slide Over and Stage Manager work: a 375pt
    /// window on an iPad gets phone density and the floating bottom bar,
    /// because that is the right design at that width.
    private func resolveAppearance(width: CGFloat) -> MemoraAppearance {
        let density: MemoraAppearance.Density
        if width < 500 || horizontalSizeClass == .compact {
            // A Mac window can be dragged this narrow, but there is no phone
            // here: the phone layout swaps the sidebar for a thumb-height
            // bottom bar, which on a desktop is navigation placed where no
            // pointer expects it. A small Mac window is a narrow window.
            #if targetEnvironment(macCatalyst)
            density = .narrow
            #else
            density = .phone
            #endif
        } else if width < 900 {
            density = .narrow
        } else {
            density = .regular
        }

        return environment.settings.appearance(
            colorScheme: systemColorScheme,
            systemReduceTransparency: systemReduceTransparency,
            systemIncreaseContrast: systemContrast == .increased,
            systemReduceMotion: systemReduceMotion,
            density: density
        )
    }
}


// MARK: - Persistent-store recovery

/// A hard failure of the local SwiftData store is different from a CloudKit
/// outage. Memora can safely fall back from CloudKit to the local persistent
/// store, but it must not accept new handwriting into an in-memory store that
/// will vanish on relaunch. This screen deliberately blocks notebook editing.
struct StorageRecoveryView: View {
    let message: String?

    @Environment(\.tokens) private var tokens

    var body: some View {
        ZStack {
            tokens.bg.ignoresSafeArea()
            AmbientDepthField()

            VStack(spacing: 18) {
                Glyph(.warning, size: 26)
                    .foregroundStyle(tokens.ink2)
                    .frame(width: 56, height: 56)
                    .glassSurface(.g2, cornerRadius: 20)

                Text("Notebook storage is unavailable")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(tokens.ink)
                    .multilineTextAlignment(.center)

                Text("Memora did not open a temporary writable notebook because that could make new writing disappear after restart. Quit and reopen Memora. If this continues, keep the app installed and contact support before removing or reinstalling it.")
                    .font(.body)
                    .foregroundStyle(tokens.ink2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)

                #if DEBUG
                if let message, !message.isEmpty {
                    Text(message)
                        .font(.caption.monospaced())
                        .foregroundStyle(tokens.ink3)
                        .textSelection(.enabled)
                        .frame(maxWidth: 560)
                }
                #endif
            }
            .padding(32)
            .glassSurface(.text, cornerRadius: 28)
            .padding(28)
        }
        .accessibilityElement(children: .combine)
    }
}
