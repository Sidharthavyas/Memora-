//
//  TrackpadWritingTests.swift
//  MemoraTests
//
//  Writing with whatever is under your hands.
//
//  The rule under test: turning trackpad writing on must open the canvas even
//  when "Only draw with Apple Pencil" is on, and turning it off must give the
//  reader back exactly the Pencil behaviour they chose. A preference that
//  could leave the page unwritable with no way out would be worse than no
//  preference at all.
//

import XCTest
@testable import Memora

@MainActor
final class TrackpadWritingTests: XCTestCase {

    private func makeDefaults() -> UserDefaults {
        let suite = UserDefaults(suiteName: "memora.tests.\(UUID().uuidString)")!
        suite.removePersistentDomain(forName: suite.description)
        return suite
    }

    func testTrackpadWritingOpensTheCanvasEvenWithPencilOnlyOn() throws {
        try XCTSkipUnless(
            PencilAvailability.canAttachApplePencil,
            "Pencil-only is ignored where no Pencil can be attached."
        )
        let state = NotebookToolState()
        state.pencilOnlyDrawing = true
        state.trackpadWriting = false
        XCTAssertFalse(state.allowsFingerDrawing)

        state.trackpadWriting = true
        XCTAssertTrue(state.allowsFingerDrawing)
    }

    func testTurningItOffRestoresThePencilPreferenceExactly() throws {
        try XCTSkipUnless(
            PencilAvailability.canAttachApplePencil,
            "Pencil-only is ignored where no Pencil can be attached."
        )
        let state = NotebookToolState()
        state.pencilOnlyDrawing = true
        state.trackpadWriting = true
        XCTAssertTrue(state.allowsFingerDrawing)

        state.trackpadWriting = false
        // The Pencil preference was never rewritten, so the iPad behaves
        // exactly as the reader left it.
        XCTAssertTrue(state.pencilOnlyDrawing)
        XCTAssertFalse(state.allowsFingerDrawing)
    }

    /// The iPhone regression: "Only draw with Apple Pencil" defaults to on,
    /// and no iPhone can pair a Pencil, so honouring it left the notebook
    /// impossible to write in — typing worked, drawing did nothing.
    func testAPhoneCanAlwaysDrawBecauseItCanHaveNoPencil() throws {
        try XCTSkipIf(
            PencilAvailability.canAttachApplePencil,
            "Only asserted where an Apple Pencil cannot exist."
        )
        let state = NotebookToolState()
        state.pencilOnlyDrawing = true
        state.trackpadWriting = false
        XCTAssertTrue(state.allowsFingerDrawing)
    }

    /// The preference is ignored on such a device, never rewritten, so an iPad
    /// on the same account still opens with the behaviour its reader chose.
    func testThePencilPreferenceSurvivesBeingIgnored() throws {
        try XCTSkipIf(
            PencilAvailability.canAttachApplePencil,
            "Only asserted where an Apple Pencil cannot exist."
        )
        let state = NotebookToolState()
        state.pencilOnlyDrawing = true
        _ = state.allowsFingerDrawing
        XCTAssertTrue(state.pencilOnlyDrawing)
    }

    func testFingerDrawingStillWorksOnItsOwnPreference() {
        let state = NotebookToolState()
        state.pencilOnlyDrawing = false
        state.trackpadWriting = false
        XCTAssertTrue(state.allowsFingerDrawing)
    }

    func testThePreferenceIsRememberedBetweenLaunches() {
        let defaults = makeDefaults()

        let first = AppSettings(defaults: defaults)
        first.trackpadWriting = true
        XCTAssertTrue(AppSettings(defaults: defaults).trackpadWriting)

        first.trackpadWriting = false
        XCTAssertFalse(AppSettings(defaults: defaults).trackpadWriting)
    }

    func testItIsOnByDefaultWhereThereCanBeNoApplePencil() throws {
        #if targetEnvironment(simulator)
        // There is no Apple Pencil to pair with a Simulator, so the notebook
        // has to be writable out of the box.
        XCTAssertTrue(AppSettings(defaults: makeDefaults()).trackpadWriting)
        #else
        throw XCTSkip("Only asserted where an Apple Pencil cannot exist.")
        #endif
    }
}
