//
//  PersistenceController.swift
//  Memora
//
//  SwiftData + optional managed CloudKit sync.
//
//  The local store is always authoritative for availability: CloudKit is a
//  synchronization transport, never a prerequisite for opening the notebook.
//  If the cloud-backed configuration cannot be opened, Memora retries the same
//  persistent store with CloudKit disabled for that launch. Only an actual
//  local-store failure falls back to memory.
//

import Foundation
import SwiftData

enum PersistenceController {

    static let schema = Schema([
        NotebookDocument.self,
        NotebookSegment.self,
        Note.self,
        DailySummary.self,
        NoteTask.self,
        NoteEvent.self,
        MarginDetection.self
    ])

    static func makeContainer(cloudSyncEnabled: Bool = AppSettings.cloudSyncPreference()) -> ModelContainer {
        if cloudSyncEnabled {
            do {
                return try makePersistentContainer(cloudKitDatabase: .automatic)
            } catch {
                // Cloud configuration/provisioning/account problems must never
                // prevent local offline use or persistence.
                didDisableCloudForSession = true
                lastCloudError = error.localizedDescription
                Log.error(Log.store, "CloudKit unavailable; retrying local store: \(error.localizedDescription)")
            }
        }

        do {
            return try makePersistentContainer(cloudKitDatabase: .none)
        } catch {
            Log.error(Log.store, "persistent store unavailable; opening recovery container: \(error.localizedDescription)")
            didFallBackToMemory = true
            lastStoreError = error.localizedDescription
            let memory = ModelConfiguration(
                "Memora-Memory",
                schema: schema,
                isStoredInMemoryOnly: true,
                allowsSave: true,
                cloudKitDatabase: .none
            )
            // If SwiftData cannot create even an in-memory store for this
            // compile-time schema, the app cannot present a writable notebook.
            return try! ModelContainer(for: schema, configurations: [memory])
        }
    }

    private static func makePersistentContainer(
        cloudKitDatabase: ModelConfiguration.CloudKitDatabase
    ) throws -> ModelContainer {
        let configuration = ModelConfiguration(
            "Memora",
            schema: schema,
            isStoredInMemoryOnly: false,
            allowsSave: true,
            cloudKitDatabase: cloudKitDatabase
        )
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    /// An in-memory container for tests and previews. CloudKit is explicitly
    /// disabled so tests never depend on entitlements or an Apple account.
    static func makeInMemoryContainer() -> ModelContainer {
        let configuration = ModelConfiguration(
            "Memora-Tests",
            schema: schema,
            isStoredInMemoryOnly: true,
            allowsSave: true,
            cloudKitDatabase: .none
        )
        return try! ModelContainer(for: schema, configurations: [configuration])
    }

    nonisolated(unsafe) private(set) static var didFallBackToMemory = false
    nonisolated(unsafe) private(set) static var didDisableCloudForSession = false
    nonisolated(unsafe) private(set) static var lastStoreError: String?
    nonisolated(unsafe) private(set) static var lastCloudError: String?
}
