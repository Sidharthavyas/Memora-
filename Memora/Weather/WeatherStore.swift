//
//  WeatherStore.swift
//  Memora
//
//  The one piece of weather state the app keeps.
//
//  Home asks for a refresh whenever it appears; this decides whether that is
//  worth a network round trip. Everything is optional by construction: the
//  published `snapshot` starts nil, and staying nil is a perfectly good
//  outcome that Home already knows how to draw (by drawing nothing).
//

import Foundation
import Observation

@MainActor
@Observable
final class WeatherStore {

    /// The current reading, or nil when there is nothing to show.
    private(set) var snapshot: WeatherSnapshot?

    /// The Apple Weather mark and legal link that must accompany a live
    /// reading. Looked up once, after the first reading arrives.
    private(set) var attribution: WeatherAttributionInfo?

    private let provider: WeatherProvider

    /// A reading is reused for this long. Home is visited often; the weather
    /// is not news.
    private let refreshInterval: TimeInterval = 15 * 60

    private var lastRefresh: Date?
    private var inFlight: Task<Void, Never>?

    init(provider: WeatherProvider) {
        self.provider = provider
    }

    /// Refreshes if the last reading is stale. Safe to call on every appearance:
    /// a fresh reading is a no-op and a refresh already running is joined
    /// rather than duplicated.
    func refreshIfStale() async {
        if let lastRefresh, Date.now.timeIntervalSince(lastRefresh) < refreshInterval, snapshot != nil {
            return
        }
        if let inFlight {
            await inFlight.value
            return
        }

        let task = Task { [provider] in
            let result = await provider.currentWeather()
            // A failed refresh keeps the last good reading rather than blanking
            // the row — a stale temperature is better than a flicker.
            if let result {
                self.snapshot = result
                self.lastRefresh = .now
                // Apple's mark belongs only beside Apple's data.
                if !result.isAppleWeather {
                    self.attribution = nil
                } else if self.attribution == nil {
                    self.attribution = await provider.attribution()
                }
            }
        }
        inFlight = task
        await task.value
        inFlight = nil
    }
}
