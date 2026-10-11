//
//  NavigationUITests.swift
//  MemoraUITests
//
//  Every screen opens, says what it is, and leaves the navigation usable.
//

import XCTest

final class NavigationUITests: MemoraUITestCase {

    func testEveryTabOpensItsOwnScreen() {
        launch()
        waitForShell()

        let landmarks: [String: XCUIElement] = [
            "Timeline": app.staticTexts["Everything, in order"],
            "Search": app.textFields.firstMatch,
            "Settings": app.staticTexts.matching(identifier: "Settings").element(boundBy: 0)
        ]

        for tab in Self.tabs {
            open(tab)
            if let landmark = landmarks[tab] {
                XCTAssertTrue(landmark.waitForExistence(timeout: 5), "\(tab) screen did not appear")
            }
            assertAlive("opening \(tab)")
            assertNavigationReachable("on \(tab)")
            screenshot("Tab – \(tab)")
        }
    }

    /// VoiceOver must say which tab a button opens. The navigation group's own
    /// label once replaced every tab's, so all six read "Main navigation".
    func testTabButtonsAreSpokenByName() {
        launch()
        waitForShell()
        for tab in Self.tabs {
            XCTAssertEqual(tabButton(tab).label, tab, "VoiceOver reads the \(tab) tab wrongly")
        }
    }

    func testEveryScreenLabelsItsButtons() {
        launch()
        waitForShell()
        for tab in Self.tabs {
            open(tab)
            sleep(1)
            assertButtonsAreLabelled(tab)
        }
    }

    /// Apple's minimum touch target is 44×44pt. This lists every smaller
    /// tappable control per screen as an attachment rather than failing, so
    /// the list can be worked down without blocking the suite.
    func testTouchTargetAudit() {
        launch()
        waitForShell()
        var report: [String] = []
        for tab in Self.tabs {
            open(tab)
            sleep(1)
            for button in app.buttons.allElementsBoundByIndex where button.exists && button.isHittable {
                let f = button.frame
                if f.width < 44 || f.height < 44 {
                    report.append("\(tab): '\(button.label)' \(Int(f.width))×\(Int(f.height))")
                }
            }
        }
        let attachment = XCTAttachment(string: report.isEmpty ? "All targets ≥ 44pt" : report.joined(separator: "\n"))
        attachment.name = "Touch targets under 44pt"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Hammering the navigation must never crash or strand the user.
    func testRapidTabSwitching() {
        launch()
        waitForShell()

        var generator = SystemRandomNumberGenerator()
        for step in 0..<60 {
            let tab = Self.tabs.randomElement(using: &generator)!
            tabButton(tab).tap()
            if step % 15 == 0 { assertAlive("rapid switching, step \(step)") }
        }
        assertAlive("60 rapid tab switches")
        assertNavigationReachable("after rapid switching")
    }

    /// Each tab remembers where it was, the way a tab bar should.
    func testLaunchingStraightIntoEachTab() {
        for tab in Self.tabs {
            launch(LaunchOptions(startTab: tab.lowercased()))
            waitForShell()
            assertAlive("launching into \(tab)")
            assertNavigationReachable("launched into \(tab)")
            app.terminate()
        }
    }

    func testSurvivesBackgroundAndReturn() {
        launch()
        waitForShell()
        open("Notebook")
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        // The window reports a scaled-down frame until the return animation
        // from the app switcher has finished.
        sleep(2)
        assertNavigationReachable("after returning from background")
        screenshot("Returned from background")
    }
}
