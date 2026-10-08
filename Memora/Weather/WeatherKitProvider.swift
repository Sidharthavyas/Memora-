//
//  WeatherKitProvider.swift
//  Memora
//
//  The real weather source: CoreLocation for where, WeatherKit for what.
//
//  Provisioning (the part that cannot be done in code)
//  ---------------------------------------------------
//  WeatherKit needs, on a paid Apple Developer account:
//    1. the WeatherKit capability enabled for the App ID, and
//    2. the `com.apple.developer.weatherkit` entitlement in the app.
//  Until both exist, `WeatherService` fails at runtime. That is handled here
//  the same way every other unavailability is — by returning nil — so an
//  unprovisioned build is not a broken build, just one without weather.
//  Both live on the Memora App ID and in Config/Memora.entitlements.
//
//  Location policy
//  ---------------
//  Memora asks for location only when it is about to use it, never at launch,
//  and only "when in use". A refusal is final and silent: `authorizationDenied`
//  is remembered for the lifetime of the process so the app cannot end up
//  asking again on every visit to Home.
//

import Foundation
import CoreLocation
import WeatherKit

// MARK: - Provider

/// Live weather for the device's current place.
struct WeatherKitProvider: WeatherProvider {

    private let locator: CurrentLocationProvider

    init(locator: CurrentLocationProvider = CurrentLocationProvider()) {
        self.locator = locator
    }

    /// The longest Home will wait on WeatherKit once the location is known.
    /// Without it, a request that never answers leaves the row blank for the
    /// whole session and no sample can stand in for it in development.
    private let requestDeadline: Duration = .seconds(10)

    func currentWeather() async -> WeatherSnapshot? {
        guard let placemark = await locator.currentPlace() else { return nil }

        do {
            // Only the current conditions: Home shows one temperature, and
            // the full forecast (hourly, daily, air quality, alerts) is a far
            // larger and slower request for data nothing reads.
            let current = try await withDeadline(requestDeadline) {
                try await WeatherService.shared.weather(for: placemark.location, including: .current)
            }
            return WeatherSnapshot(
                temperature: current.temperature.converted(to: .celsius),
                symbolName: current.symbolName,
                condition: current.condition.description,
                placeName: placemark.name,
                isAppleWeather: true
            )
        } catch {
            // The overwhelmingly likely causes are a missing entitlement, no
            // network or a timeout. None is worth a word to the reader.
            Log.info(Log.lifecycle, "weather unavailable: \(error.localizedDescription)")
            return nil
        }
    }

    func attribution() async -> WeatherAttributionInfo? {
        guard let attribution = try? await WeatherService.shared.attribution else {
            return .fallback
        }
        return WeatherAttributionInfo(
            markLightURL: attribution.combinedMarkLightURL,
            markDarkURL: attribution.combinedMarkDarkURL,
            legalPageURL: attribution.legalPageURL
        )
    }
}

// MARK: - Deadline

private struct WeatherTimeout: LocalizedError {
    var errorDescription: String? { "WeatherKit did not answer in time" }
}

/// Runs `operation`, giving up with `WeatherTimeout` after `deadline`.
private func withDeadline<T: Sendable>(
    _ deadline: Duration,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: deadline)
            throw WeatherTimeout()
        }
        defer { group.cancelAll() }
        return try await group.next()!
    }
}

// MARK: - Location

/// Where the device is, plus the name of that place.
///
/// Main-actor bound, and that is a correctness requirement rather than a
/// convenience: `CLLocationManager` delivers its delegate callbacks on the
/// queue it was created on, so a manager built inside an `actor` lands on a
/// cooperative-pool thread with no run loop and its callbacks never arrive at
/// all. The main actor also serialises concurrent askers for free, which is
/// what keeps this to one authorization prompt and one fix.
@MainActor
final class CurrentLocationProvider {

    struct Place: Sendable {
        let location: CLLocation
        let name: String?
    }

    /// A denial is remembered so Home cannot re-prompt on every appearance.
    private var isDenied = false
    private var cached: Place?
    private var cachedAt: Date?

    /// A fix is good for this long. Weather does not move faster than the
    /// reader does, and this keeps a scroll back to Home from hitting the
    /// network again.
    private let cacheLifetime: TimeInterval = 15 * 60

    func currentPlace() async -> Place? {
        if let cached, let cachedAt, Date.now.timeIntervalSince(cachedAt) < cacheLifetime {
            return cached
        }
        guard !isDenied else { return nil }

        let delegate = LocationDelegate()
        guard let location = await delegate.requestLocation() else {
            // Distinguish "denied" (never ask again) from "failed this time".
            if delegate.wasDenied { isDenied = true }
            return nil
        }

        let name = await reverseGeocode(location)
        let place = Place(location: location, name: name)
        cached = place
        cachedAt = .now
        return place
    }

    private func reverseGeocode(_ location: CLLocation) async -> String? {
        let placemarks = try? await CLGeocoder().reverseGeocodeLocation(location)
        guard let placemark = placemarks?.first else { return nil }
        return placemark.locality ?? placemark.subAdministrativeArea ?? placemark.administrativeArea
    }
}

// MARK: - One-shot CLLocationManager bridge

/// Bridges `CLLocationManager`'s delegate callbacks to one `await`.
///
/// Every path resumes the continuation exactly once, including the timeout:
/// a location request that is never answered — no fix indoors, a simulator with
/// no simulated location, authorization left sitting on the prompt — would
/// otherwise leave the caller suspended forever and the weather row
/// permanently blank, with no error to explain it.
@MainActor
private final class LocationDelegate: NSObject, CLLocationManagerDelegate {

    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation?, Never>?
    private var timeout: Task<Void, Never>?

    /// Set when the user has refused, so the caller can stop asking for good.
    private(set) var wasDenied = false

    /// Long enough for a cold fix, short enough that the fallback still feels
    /// like part of the same page load.
    private let deadline: Duration = .seconds(8)

    func requestLocation() async -> CLLocation? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation

            timeout = Task { [weak self] in
                try? await Task.sleep(for: self?.deadline ?? .seconds(8))
                guard !Task.isCancelled else { return }
                self?.resume(with: nil)
            }

            manager.delegate = self
            // Whole-city accuracy is all a temperature needs, and it is the
            // cheapest fix the device can give.
            manager.desiredAccuracy = kCLLocationAccuracyReduced

            switch manager.authorizationStatus {
            case .notDetermined:
                manager.requestWhenInUseAuthorization()
            case .restricted, .denied:
                wasDenied = true
                resume(with: nil)
            default:
                manager.requestLocation()
            }
        }
    }

    private func resume(with location: CLLocation?) {
        guard let pending = continuation else { return }
        continuation = nil
        timeout?.cancel()
        timeout = nil
        pending.resume(returning: location)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .notDetermined:
            break                                   // still waiting on the prompt
        case .restricted, .denied:
            wasDenied = true
            resume(with: nil)
        default:
            manager.requestLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        resume(with: locations.last)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        resume(with: nil)
    }
}
