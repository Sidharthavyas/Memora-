//
//  InteractionUITests.swift
//  MemoraUITests
//
//  Trying to break the screens people type, write and tap on.
//

import XCTest

final class InteractionUITests: MemoraUITestCase {

    // MARK: Onboarding

    func testFirstRunOnboardingReachesTheApp() {
        launch(LaunchOptions(onboarded: false))
        XCTAssertTrue(app.staticTexts["Just write."].waitForExistence(timeout: 20), "Onboarding did not start")
        screenshot("Onboarding – first page")

        // Walk forward with whatever the primary action is called on each
        // page, then skip the optional permissions.
        for _ in 0..<6 {
            if tabButton("Settings").exists { break }
            let skip = app.buttons["Skip"]
            if skip.exists && skip.isHittable { skip.tap(); continue }
            let next = app.buttons.allElementsBoundByIndex.last { $0.isHittable && !$0.label.isEmpty }
            XCTAssertNotNil(next, "Onboarding page has nothing to tap")
            next?.tap()
            sleep(1)
        }
        XCTAssertTrue(tabButton("Settings").waitForExistence(timeout: 10), "Onboarding never reached the app")
        assertNavigationReachable("after onboarding")
    }

    // MARK: Search

    func testSearchSurvivesHostileInput() {
        launch()
        waitForShell()
        open("Search")
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))

        let inputs = [
            "kitchen",                                   // a real match
            "zzzzzzzzzzzz no such note",                 // nothing found
            String(repeating: "very long query ", count: 30),
            "👩‍💻🚀🧪 émoji ünïcode 中文 العربية",
            "%_*?[](){}^$|\\\"'`; DROP TABLE notes;--",
            "   ",
        ]
        for text in inputs {
            field.tap()
            field.typeText(text)
            sleep(1)
            assertAlive("searching for \(text.prefix(20))")
            screenshot("Search – \(text.prefix(24))")
            // Clear for the next one.
            if let value = field.value as? String, !value.isEmpty {
                field.tap()
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count + 5))
            }
        }
        assertNavigationReachable("after hostile search input")
    }

    func testSearchResultOpensTheNote() {
        launch()
        waitForShell()
        open("Search")
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("kitchen")

        let result = app.buttons.containing(NSPredicate(format: "label CONTAINS[c] 'kitchen'")).firstMatch
        guard result.waitForExistence(timeout: 5) else {
            screenshot("Search – no kitchen result")
            return XCTFail("The seeded 'Kitchen measurements' note did not appear in search")
        }
        result.tap()
        sleep(1)
        assertAlive("opening a search result")
        screenshot("Search – opened result")
    }

    // MARK: Notebook

    /// Scribbling fast, all over the page, must never crash or lose the shell.
    func testScribblingOnTheNotebook() {
        launch(LaunchOptions(startTab: "notebook"))
        waitForShell()
        sleep(2)   // the page's ink installs before it accepts the pen

        let window = app.windows.firstMatch
        let frame = window.frame
        for i in 0..<12 {
            let y = 0.25 + Double(i % 6) * 0.1
            let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: y))
            let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: y + 0.03))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        assertAlive("scribbling \(Int(frame.width))×\(Int(frame.height))")
        screenshot("Notebook – after scribbling")

        // Leave and come back: the page must still be there.
        open("Home")
        open("Notebook")
        sleep(1)
        assertAlive("returning to the notebook")
        screenshot("Notebook – after returning")
    }

    // MARK: Settings

    /// Regression: the iCloud row showed a chevron and did nothing.
    func testTheICloudRowOpensItsPage() {
        launch()
        waitForShell()
        open("Settings")
        let row = app.buttons["iCloud notebook sync"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(app.staticTexts["Saved on this device"].waitForExistence(timeout: 5),
                      "Tapping iCloud did not open anything")
        screenshot("Settings – iCloud")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Export notebook'")).firstMatch.exists)
    }

    func testSettingsPagesOpenAndClose() {
        launch()
        waitForShell()
        open("Settings")

        for page in ["Privacy", "Export"] {
            let row = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", page)).firstMatch
            guard row.waitForExistence(timeout: 5) else { XCTFail("No \(page) row in Settings"); continue }
            if !row.isHittable { app.swipeUp() }
            row.tap()
            sleep(1)
            assertAlive("opening \(page)")
            screenshot("Settings – \(page)")
            let back = app.buttons["Back"].firstMatch
            if back.exists { back.tap() } else { app.swipeRight() }
            sleep(1)
        }
        assertNavigationReachable("after Settings sub-pages")
    }
}
