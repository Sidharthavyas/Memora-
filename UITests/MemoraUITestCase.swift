//
//  MemoraUITestCase.swift
//  MemoraUITests
//
//  Shared launch and navigation for the UI suite.
//
//  Every test launches the app with `-MemoraUITesting YES`, which (in
//  development builds only) opens a fresh in-memory notebook seeded with the
//  sample notes and switches weather off, so no test depends on what an
//  earlier run wrote or on a location prompt. Onboarding is marked complete
//  through the launch arguments unless a test asks for it.
//
//  Screenshots are attached to the result bundle for every screen a test
//  visits ("keepAlways"), so a run doubles as a visual review: open the
//  .xcresult in Xcode, or the report the run script prints.
//

import XCTest

class MemoraUITestCase: XCTestCase {

    let app = XCUIApplication()

    /// Tabs in the order the shell shows them.
    static let tabs = ["Home", "Notebook", "Timeline", "Search", "Calendar", "Settings"]

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: Launch

    struct LaunchOptions {
        var onboarded = true
        var startTab: String?
        var dark = false
        /// A UIContentSizeCategory raw value, e.g. accessibility XXXL.
        var contentSize: String?
        var rightToLeft = false
        var reduceMotion = false
        /// Typed onto page 1 instead of the sample notebook (-MemoraUITestNote).
        var note: String?
    }

    func launch(_ options: LaunchOptions = LaunchOptions()) {
        var args = ["-MemoraUITesting", "YES"]
        args += ["-memora.onboarding.complete", options.onboarded ? "YES" : "NO"]
        if let tab = options.startTab { args += ["-MemoraStartTab", tab] }
        if options.dark { args += ["-memora.appearance.theme", "dark"] }
        if let size = options.contentSize { args += ["-UIPreferredContentSizeCategoryName", size] }
        if options.reduceMotion { args += ["-memora.a11y.reduceMotion", "YES"] }
        if let note = options.note { args += ["-MemoraUITestNote", note] }
        if options.rightToLeft {
            args += ["-AppleTextDirection", "YES", "-NSForceRightToLeftWritingDirection", "YES"]
        }
        app.launchArguments = args
        app.launch()
    }

    /// Waits until the shell (not the splash) is on screen.
    func waitForShell(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(
            tabButton("Settings").waitForExistence(timeout: 20),
            "The app never got past the splash screen",
            file: file, line: line
        )
    }

    // MARK: Navigation

    /// The navigation button for a tab, by its stable identifier ("tab.home")
    /// rather than its label: a task row's "Calendar" button shares the
    /// Calendar tab's label.
    func tabButton(_ title: String) -> XCUIElement {
        app.buttons["tab.\(title.lowercased())"]
    }

    func open(_ tab: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = tabButton(tab)
        XCTAssertTrue(button.waitForExistence(timeout: 5), "No \(tab) tab button", file: file, line: line)
        XCTAssertTrue(button.isHittable, "\(tab) tab button is covered or off screen", file: file, line: line)
        button.tap()
    }

    // MARK: Checks

    /// The app is still running in the foreground — nothing crashed.
    func assertAlive(_ context: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(app.state, .runningForeground, "App is not running after: \(context)", file: file, line: line)
    }

    /// Every main navigation button exists, is on screen and can be tapped.
    func assertNavigationReachable(_ context: String, file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch.frame
        for tab in Self.tabs {
            let button = tabButton(tab)
            XCTAssertTrue(button.exists, "\(tab) button missing (\(context))", file: file, line: line)
            XCTAssertTrue(button.isHittable, "\(tab) button not tappable (\(context))", file: file, line: line)
            XCTAssertTrue(window.contains(button.frame),
                          "\(tab) button is partly off screen (\(context)): \(button.frame) not in \(window)",
                          file: file, line: line)
        }
    }

    /// Buttons a person can see must say what they do to VoiceOver.
    func assertButtonsAreLabelled(_ context: String, file: StaticString = #filePath, line: UInt = #line) {
        let unlabelled = app.buttons.allElementsBoundByIndex
            .filter { $0.exists && $0.isHittable && $0.label.trimmingCharacters(in: .whitespaces).isEmpty }
        XCTAssertTrue(unlabelled.isEmpty,
                      "\(unlabelled.count) tappable button(s) with no accessibility label on \(context): \(unlabelled.map { $0.frame })",
                      file: file, line: line)
    }

    func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
