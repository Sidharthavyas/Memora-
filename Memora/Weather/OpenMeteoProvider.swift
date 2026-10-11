//
//  OpenMeteoProvider.swift
//  Memora
//
//  A real current temperature for development builds, from Open-Meteo.
//
//  WeatherKit only answers an app signed for an App ID with the WeatherKit
//  capability. Debug builds are com.memora.notebook.dev, which has none, so in
//  the Simulator WeatherKit always fails and Home would show no weather at
//  all. Open-Meteo (open-meteo.com) needs no key or account, which makes it a
//  real reading to design and test against.
//
//  Development and staging only. Open-Meteo's free tier is for non-commercial
//  use, and its data carries no Apple attribution, so release builds use
//  WeatherKit alone (see AppConfig.weatherProvider).
//

import Foundation

struct OpenMeteoProvider: WeatherProvider {

    private let locator: CurrentLocationProvider
    private let session: URLSession

    init(locator: CurrentLocationProvider, session: URLSession = .shared) {
        self.locator = locator
        self.session = session
    }

    func currentWeather() async -> WeatherSnapshot? {
        guard let place = await locator.currentPlace() else { return nil }

        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.3f", place.location.coordinate.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.3f", place.location.coordinate.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code,is_day")
        ]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 10

        do {
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            let current = try JSONDecoder().decode(Response.self, from: data).current
            let (symbol, condition) = Self.describe(code: current.weather_code, isDay: current.is_day != 0)
            return WeatherSnapshot(
                temperature: Measurement(value: current.temperature_2m, unit: .celsius),
                symbolName: symbol,
                condition: condition,
                placeName: place.name
            )
        } catch {
            Log.info(Log.lifecycle, "Open-Meteo weather unavailable: \(error.localizedDescription)")
            return nil
        }
    }

    private struct Response: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double
            let weather_code: Int
            let is_day: Int
        }
        let current: Current
    }

    /// WMO weather interpretation codes, as Open-Meteo reports them, mapped to
    /// the same SF Symbols WeatherKit would supply.
    static func describe(code: Int, isDay: Bool) -> (symbol: String, condition: String) {
        switch code {
        case 0:            return (isDay ? "sun.max.fill" : "moon.stars.fill", "Clear")
        case 1:            return (isDay ? "sun.max.fill" : "moon.fill", "Mostly clear")
        case 2:            return (isDay ? "cloud.sun.fill" : "cloud.moon.fill", "Partly cloudy")
        case 3:            return ("cloud.fill", "Cloudy")
        case 45, 48:       return ("cloud.fog.fill", "Fog")
        case 51, 53, 55:   return ("cloud.drizzle.fill", "Drizzle")
        case 56, 57:       return ("cloud.sleet.fill", "Freezing drizzle")
        case 61, 63:       return ("cloud.rain.fill", "Rain")
        case 65:           return ("cloud.heavyrain.fill", "Heavy rain")
        case 66, 67:       return ("cloud.sleet.fill", "Freezing rain")
        case 71, 73, 75, 77: return ("cloud.snow.fill", "Snow")
        case 80, 81, 82:   return ("cloud.rain.fill", "Showers")
        case 85, 86:       return ("cloud.snow.fill", "Snow showers")
        case 95, 96, 99:   return ("cloud.bolt.rain.fill", "Thunderstorm")
        default:           return ("cloud.fill", "Cloudy")
        }
    }
}

/// Tries WeatherKit first and falls back to another real source.
///
/// Development and staging only: in the Simulator WeatherKit cannot answer, so
/// Open-Meteo's live reading stands in. Never a made-up number.
struct DevelopmentWeatherProvider: WeatherProvider {

    var primary: WeatherProvider
    var fallback: WeatherProvider

    func currentWeather() async -> WeatherSnapshot? {
        if let reading = await primary.currentWeather() { return reading }
        return await fallback.currentWeather()
    }

    func attribution() async -> WeatherAttributionInfo? {
        await primary.attribution()
    }
}
