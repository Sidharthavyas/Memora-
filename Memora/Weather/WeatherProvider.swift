//
//  WeatherProvider.swift
//  Memora
//
//  One line of weather, beside the date.
//
//  Weather is the least important thing on Home, and the code says so. It is
//  behind a protocol for one reason: WeatherKit needs a capability on a paid
//  Apple Developer account and an entitlement in the app, and until that is
//  provisioned the real provider cannot return anything. The protocol lets the
//  design be built, seen and tuned today, and lets the real source drop in
//  later without touching a single view.
//
//  Failure policy (non-negotiable, and the reason nothing here throws loudly):
//  weather never interrupts. No alert, no error row, no retry button, no
//  permission nag. If the location is unknown, the entitlement is missing, the
//  network is gone or the account is not provisioned, the weather simply is
//  not there and Home looks exactly as it did before this file existed.
//

import Foundation

// MARK: - What Home actually needs

/// A resolved, display-ready weather reading.
///
/// Deliberately not `WeatherKit.CurrentWeather`: Home needs a temperature, a
/// glyph and a word, and modelling exactly that keeps WeatherKit's types from
/// leaking into the design system.
struct WeatherSnapshot: Equatable, Sendable {

    /// Always stored in Celsius; formatting converts to the reader's locale.
    var temperature: Measurement<UnitTemperature>

    /// SF Symbol name. WeatherKit supplies these directly.
    var symbolName: String

    /// One word, sentence case — "Clear", "Light rain".
    var condition: String

    /// Nearest town or city, when reverse geocoding produced one.
    var placeName: String?

    /// The temperature in the reader's own units, rounded to a whole degree.
    ///
    /// `.measurement` formatting follows the locale's temperature preference,
    /// so a US reader sees °F and everyone else sees °C without a setting.
    var formattedTemperature: String {
        temperature.formatted(
            .measurement(
                width: .narrow,
                usage: .weather,
                numberFormatStyle: .number.precision(.fractionLength(0))
            )
        )
    }

    /// What VoiceOver reads instead of "72° sun.max".
    var accessibilityDescription: String {
        var parts = [condition, formattedTemperature]
        if let placeName { parts.append("in \(placeName)") }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Attribution

/// What WeatherKit's terms require beside Apple's weather data: the Apple
/// Weather mark and a link to the legal attribution page.
///
/// App Review rejects a WeatherKit app that shows a temperature without both,
/// so this is not decoration. The mark URLs come from WeatherKit itself; the
/// fallback is the documented legal page, used when that lookup has not
/// answered yet, so the link can never be missing.
struct WeatherAttributionInfo: Equatable, Sendable {

    /// The Apple Weather combined mark, for light and dark backgrounds.
    var markLightURL: URL?
    var markDarkURL: URL?

    /// "Other data sources" — Apple's legal attribution page.
    var legalPageURL: URL

    static let fallback = WeatherAttributionInfo(
        markLightURL: nil,
        markDarkURL: nil,
        legalPageURL: URL(string: "https://weatherkit.apple.com/legal-attribution.html")!
    )
}

// MARK: - The seam

/// Anything that can produce one current reading.
///
/// `Sendable` because the real implementation talks to the network from a
/// detached context; the store hops the result back to the main actor.
protocol WeatherProvider: Sendable {

    /// The current reading, or `nil` when weather is unavailable for any
    /// reason at all. Implementations must not throw: an unavailable reading
    /// is an ordinary, expected outcome here, not an error to be handled.
    func currentWeather() async -> WeatherSnapshot?

    /// The attribution that must accompany this provider's readings, or `nil`
    /// when its data needs none (sample data is not Apple's).
    func attribution() async -> WeatherAttributionInfo?
}

extension WeatherProvider {
    func attribution() async -> WeatherAttributionInfo? { nil }
}

// MARK: - Sample

/// A fixed reading, for previews, tests, and any build where the WeatherKit
/// capability is not provisioned yet.
///
/// It returns something plausible rather than something obviously fake so the
/// layout can be judged honestly — a two-digit temperature and a real symbol
/// occupy the same space the live reading will.
struct SampleWeatherProvider: WeatherProvider {

    var snapshot: WeatherSnapshot = WeatherSnapshot(
        temperature: Measurement(value: 21, unit: .celsius),
        symbolName: "cloud.sun.fill",
        condition: "Partly cloudy",
        placeName: nil
    )

    func currentWeather() async -> WeatherSnapshot? { snapshot }
}

/// A provider that never has anything to say. Used when weather is switched
/// off, so callers never need a nil provider.
struct UnavailableWeatherProvider: WeatherProvider {
    func currentWeather() async -> WeatherSnapshot? { nil }
}

/// Tries a real source first and falls back to sample data.
///
/// Development and staging only. WeatherKit cannot return anything until the
/// capability is provisioned, and a permanently empty row would leave the
/// design unreviewable for as long as that takes — so during development an
/// unavailable reading becomes a plausible one. Production never substitutes:
/// it shows the truth or shows nothing.
struct DevelopmentWeatherProvider: WeatherProvider {

    var live: WeatherProvider
    var fallback: WeatherProvider = SampleWeatherProvider()

    func currentWeather() async -> WeatherSnapshot? {
        if let real = await live.currentWeather() { return real }
        return await fallback.currentWeather()
    }

    func attribution() async -> WeatherAttributionInfo? {
        await live.attribution()
    }
}

