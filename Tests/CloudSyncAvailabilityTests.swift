//
//  CloudSyncAvailabilityTests.swift
//  MemoraTests
//
//  The build-level iCloud switch overrides the reader's stored preference.
//

import XCTest
@testable import Memora

final class CloudSyncAvailabilityTests: XCTestCase {

    private var defaults: UserDefaults!
    private let suiteName = "CloudSyncAvailabilityTests"

    override func setUp() {
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    func testBuildWithoutSyncIgnoresAStoredPreference() {
        defaults.set(true, forKey: AppSettings.StorageKey.iCloudSync)
        XCTAssertFalse(AppSettings.cloudSyncPreference(defaults: defaults, buildAllowsSync: false))
    }

    func testBuildWithSyncDefaultsToOn() {
        XCTAssertTrue(AppSettings.cloudSyncPreference(defaults: defaults, buildAllowsSync: true))
    }

    func testBuildWithSyncHonoursAReaderWhoTurnedItOff() {
        defaults.set(false, forKey: AppSettings.StorageKey.iCloudSync)
        XCTAssertFalse(AppSettings.cloudSyncPreference(defaults: defaults, buildAllowsSync: true))
    }

    /// This build ships with sync off (MemoraCloudSyncAvailable = NO).
    func testShippedBuildDoesNotOfferSync() {
        XCTAssertFalse(AppConfig.isCloudSyncAvailable)
    }
}
