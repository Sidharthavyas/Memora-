//
//  AppConfig.swift
//  Memora
//
//  Build configuration. Development / Staging / Production.
//
//  The iOS app knows exactly one thing about intelligence: the URL of the
//  Memora backend. It does not know which model is behind it, which provider,
//  or that a provider exists at all. Changing the model is a backend
//  environment change — see README, "Switching the AI model".
//
//  Nothing secret lives here. There is no API key in this app, in its
//  Info.plist, in its asset catalogue or in its build settings.
//

import Foundation

enum AppEnvironmentKind: String, Sendable {
    case development
    case staging
    case production
}

struct AppConfig: Sendable {

    let environment: AppEnvironmentKind
    let apiBaseURL: URL
    let logLevel: LogLevel
    /// Debug affordances (seed data controls, location debugging) are compiled
    /// out of release builds entirely.
    let showsDebugTools: Bool
    /// Request timeout for intelligence calls. Writing never waits on this.
    let aiRequestTimeout: TimeInterval

    static let current: AppConfig = .resolve()

    // MARK: Resolution
    //
    // Priority order:
    //   1. UserDefaults override  (developer setting, debug builds only)
    //   2. Info.plist key         (set per-configuration by the .xcconfig files)
    //   3. Compiled-in default    (so a fresh clone runs with no setup)

    private static func resolve() -> AppConfig {
        #if DEBUG
        let kind = AppEnvironmentKind(
            rawValue: infoString("MemoraEnvironment") ?? ""
        ) ?? .development
        #else
        let kind = AppEnvironmentKind(
            rawValue: infoString("MemoraEnvironment") ?? ""
        ) ?? .production
        #endif

        let urlString = overrideBaseURL()
            ?? infoString("MemoraAPIBaseURL")
            ?? defaultBaseURL(for: kind)

        let url = URL(string: urlString) ?? URL(string: defaultBaseURL(for: kind))!

        switch kind {
        // A whole day summarised by a thinking model measures 15-40 seconds
        // end to end. The old 30/25s ceilings cut the connection while the
        // Worker was still answering, which read as "it didn't come back"
        // even on a successful generation. Nothing waits on this: writing
        // never blocks, and the summary arrives when it arrives.
        case .development:
            return AppConfig(
                environment: .development,
                apiBaseURL: url,
                logLevel: .debug,
                showsDebugTools: true,
                aiRequestTimeout: requestTimeout(for: .development)
            )
        case .staging:
            return AppConfig(
                environment: .staging,
                apiBaseURL: url,
                logLevel: .info,
                showsDebugTools: true,
                aiRequestTimeout: requestTimeout(for: .staging)
            )
        case .production:
            return AppConfig(
                environment: .production,
                apiBaseURL: url,
                logLevel: .error,
                showsDebugTools: false,
                aiRequestTimeout: requestTimeout(for: .production)
            )
        }
    }

    /// How long a Daily Summary request may take. Production was 20 s —
    /// shorter than one Worker model attempt (45 s) and than a real day's
    /// summary (15–40 s measured) — so the TestFlight/App Store build gave
    /// up on most summaries. Nothing waits on this: writing never blocks.
    static func requestTimeout(for kind: AppEnvironmentKind) -> TimeInterval {
        switch kind {
        case .development: return 75
        case .staging: return 75
        case .production: return 90
        }
    }

    private static func defaultBaseURL(for kind: AppEnvironmentKind) -> String {
        switch kind {
        case .development:
            // The simulator reaches the host Mac on localhost. On a physical
            // iPad, set MemoraAPIBaseURL to the Mac's LAN address — see README.
            return "http://127.0.0.1:8787"
        case .staging:
            return "https://staging.api.memora.example"
        case .production:
            return "https://api.memora.example"
        }
    }

    private static func infoString(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !value.isEmpty,
              !value.hasPrefix("$(")     // unresolved build setting
        else { return nil }
        return value
    }

    private static func overrideBaseURL() -> String? {
        #if DEBUG
        guard let value = UserDefaults.standard.string(forKey: Keys.baseURLOverride),
              !value.isEmpty else { return nil }
        return value
        #else
        return nil
        #endif
    }

    enum Keys {
        static let baseURLOverride = "memora.debug.apiBaseURL"
        static let uiTesting = "MemoraUITesting"
        static let uiTestNote = "MemoraUITestNote"
    }

    /// Under UI tests only: a line to type onto the first page instead of the
    /// sample notebook, so a test controls exactly what is read (the sample's
    /// dates are relative to launch and drift past their times). Typed text
    /// goes through the same reading, extraction and detection as handwriting,
    /// minus Vision.
    @MainActor
    static var uiTestNote: String? {
        guard isUITesting,
              let text = UserDefaults.standard.string(forKey: Keys.uiTestNote),
              !text.isEmpty else { return nil }
        return text
    }

    /// True when the UI test suite launched the app with `-MemoraUITesting YES`.
    /// Development and staging builds only: a shipped app ignores the flag, so
    /// nothing a user can do switches the real notebook to a throwaway store.
    @MainActor
    static var isUITesting: Bool {
        current.showsDebugTools && UserDefaults.standard.bool(forKey: Keys.uiTesting)
    }

    /// Whether this build offers iCloud sync at all — `MemoraCloudSyncAvailable`
    /// in Config/Base.xcconfig. Off, the reader's own iCloud preference is
    /// never consulted and the notebook stays on the device.
    ///
    /// Anything but an explicit YES reads as off, so a missing or unresolved
    /// key can never switch sync on by accident.
    nonisolated static var isCloudSyncAvailable: Bool {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "MemoraCloudSyncAvailable") as? String else {
            return false
        }
        return ["yes", "true", "1"].contains(value.lowercased())
    }
}

extension AppConfig {
    /// Release builds intentionally ship with reserved `.example` endpoints
    /// until the deployment operator supplies the real HTTPS backend URL.
    /// Treating those placeholders as unavailable prevents a skipped release
    /// preflight from turning into requests to an assumed host.
    var isBackendConfigured: Bool {
        guard let host = apiBaseURL.host?.lowercased(), !host.isEmpty else {
            return false
        }
        return host != "example" && !host.hasSuffix(".example")
    }

    /// Versioned intelligence endpoint. The version lives in the path so the
    /// backend can evolve the schema without breaking shipped apps.
    var dailySummaryURL: URL {
        apiBaseURL.appendingPathComponent("api/v1/ai/daily-summary")
    }

    var healthURL: URL {
        apiBaseURL.appendingPathComponent("api/v1/health")
    }

    /// Where Home's weather reading comes from. Every source is real — there
    /// is no sample reading in any build.
    ///
    /// Release builds use WeatherKit alone. Development and staging try
    /// WeatherKit first and fall back to Open-Meteo, because Debug builds
    /// (com.memora.notebook.dev) have no WeatherKit capability and the
    /// Simulator would otherwise never show a temperature.
    @MainActor
    var weatherProvider: WeatherProvider {
        let locator = CurrentLocationProvider()
        let weatherKit = WeatherKitProvider(locator: locator)
        guard showsDebugTools else { return weatherKit }
        return DevelopmentWeatherProvider(
            primary: weatherKit,
            fallback: OpenMeteoProvider(locator: locator)
        )
    }
}
