//
//  ScrollPerformanceUITests.swift
//  MemoraUITests
//
//  Scroll smoothness, measured: hitch time ratio (ms of late frames per
//  second of scrolling) while flicking through Settings and Home. Settings was
//  reported to feel laggy next to the other screens.
//
//  Simulator numbers are for comparing screens and before/after a change, not
//  absolute device performance — confirm on an iPad with Instruments.
//

import XCTest

final class ScrollPerformanceUITests: MemoraUITestCase {

    private func measureScrolling(on tab: String) {
        launch()
        waitForShell()
        open(tab)
        sleep(1)
        let scroll = app.scrollViews.firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 5))

        let options = XCTMeasureOptions()
        options.iterationCount = 5
        options.invocationOptions = [.manuallyStop]
        measure(metrics: [XCTOSSignpostMetric.scrollDecelerationMetric], options: options) {
            scroll.swipeUp(velocity: .fast)
            stopMeasuring()
            scroll.swipeDown(velocity: .fast)
        }
    }

    func testSettingsScrolling() { measureScrolling(on: "Settings") }
    func testHomeScrolling() { measureScrolling(on: "Home") }
}
