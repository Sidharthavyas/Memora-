//
//  AppearanceUITests.swift
//  MemoraUITests
//
//  The same screens under the settings people actually use to read: dark
//  mode, the largest text sizes, right-to-left languages, reduced motion and
//  both orientations. A layout that only works at the default is not done.
//

import XCTest

final class AppearanceUITests: MemoraUITestCase {

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private func visitEveryTab(_ context: String) {
        waitForShell()
        for tab in Self.tabs {
            open(tab)
            assertAlive("\(context) – \(tab)")
            assertNavigationReachable("\(context) – \(tab)")
            screenshot("\(context) – \(tab)")
        }
    }

    func testDarkMode() {
        launch(LaunchOptions(dark: true))
        visitEveryTab("Dark")
    }

    func testLargestAccessibilityTextSize() {
        launch(LaunchOptions(contentSize: "UICTContentSizeCategoryAccessibilityXXXL"))
        visitEveryTab("Text AX5")
    }

    func testSmallestTextSize() {
        launch(LaunchOptions(contentSize: "UICTContentSizeCategoryXS"))
        visitEveryTab("Text XS")
    }

    func testRightToLeftLayout() {
        launch(LaunchOptions(rightToLeft: true))
        visitEveryTab("RTL")
    }

    func testReduceMotion() {
        launch(LaunchOptions(reduceMotion: true))
        visitEveryTab("Reduce motion")
    }

    func testEveryTabInBothOrientations() {
        launch()
        waitForShell()
        for tab in Self.tabs {
            open(tab)
            for orientation in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight, .portrait] {
                XCUIDevice.shared.orientation = orientation
                sleep(1)
                assertAlive("\(tab) rotated to \(orientation.rawValue)")
                assertNavigationReachable("\(tab) in orientation \(orientation.rawValue)")
            }
            XCUIDevice.shared.orientation = .landscapeLeft
            sleep(1)
            screenshot("Landscape – \(tab)")
            XCUIDevice.shared.orientation = .portrait
        }
    }

    /// Dark mode and the largest text at once, rotated: the combination most
    /// likely to push something off the edge.
    func testWorstCaseCombination() {
        launch(LaunchOptions(dark: true, contentSize: "UICTContentSizeCategoryAccessibilityXXXL"))
        waitForShell()
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(1)
        for tab in Self.tabs {
            open(tab)
            assertAlive("worst case – \(tab)")
            assertNavigationReachable("worst case – \(tab)")
            screenshot("Worst case – \(tab)")
        }
    }
}
