//
//  WeatherProviderTests.swift
//  MemoraTests
//

import XCTest
@testable import Memora

final class WeatherProviderTests: XCTestCase {

    func testOpenMeteoCodesMapToDayAndNightSymbols() {
        XCTAssertEqual(OpenMeteoProvider.describe(code: 0, isDay: true).symbol, "sun.max.fill")
        XCTAssertEqual(OpenMeteoProvider.describe(code: 0, isDay: false).symbol, "moon.stars.fill")
        XCTAssertEqual(OpenMeteoProvider.describe(code: 63, isDay: true).condition, "Rain")
        XCTAssertEqual(OpenMeteoProvider.describe(code: 95, isDay: true).symbol, "cloud.bolt.rain.fill")
        XCTAssertEqual(OpenMeteoProvider.describe(code: 1234, isDay: true).condition, "Cloudy")
    }

    func testFallbackIsUsedOnlyWhenPrimaryHasNothing() async {
        let reading = WeatherSnapshot(
            temperature: Measurement(value: 30, unit: .celsius),
            symbolName: "moon.stars.fill",
            condition: "Clear"
        )
        let empty = DevelopmentWeatherProvider(
            primary: UnavailableWeatherProvider(),
            fallback: SampleWeatherProvider(snapshot: reading)
        )
        let fallbackReading = await empty.currentWeather()
        XCTAssertEqual(fallbackReading, reading)

        let apple = WeatherSnapshot(
            temperature: Measurement(value: 18, unit: .celsius),
            symbolName: "cloud.fill",
            condition: "Cloudy",
            isAppleWeather: true
        )
        let full = DevelopmentWeatherProvider(
            primary: SampleWeatherProvider(snapshot: apple),
            fallback: SampleWeatherProvider(snapshot: reading)
        )
        let primaryReading = await full.currentWeather()
        XCTAssertEqual(primaryReading, apple)
    }
}
