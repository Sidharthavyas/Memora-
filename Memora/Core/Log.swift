//
//  Log.swift
//  Memora
//
//  Privacy-first logging.
//
//  Memora never logs handwriting, recognised text, note titles, summaries or
//  extracted people. Those are the most personal things in the app and there
//  is no engineering reason to put them in a system log where they persist,
//  get collected in sysdiagnose bundles, and outlive the note itself.
//
//  What we log: lifecycle, counts, durations, status codes, error categories.
//  Note identifiers are logged truncated, so a log can be correlated with a
//  bug report without revealing what the note says.
//

import Foundation
import OSLog

enum LogLevel: Int, Comparable, Sendable {
    case debug = 0, info, error, none
    static func < (a: LogLevel, b: LogLevel) -> Bool { a.rawValue < b.rawValue }
}

enum Log {

    private static let subsystem = Bundle.main.bundleIdentifier ?? "app.memora"

    static let notebook   = Logger(subsystem: subsystem, category: "notebook")
    static let ocr        = Logger(subsystem: subsystem, category: "ocr")
    static let ai         = Logger(subsystem: subsystem, category: "ai")
    static let store      = Logger(subsystem: subsystem, category: "persistence")
    static let calendar   = Logger(subsystem: subsystem, category: "calendar")
    static let navigation = Logger(subsystem: subsystem, category: "navigation")
    static let lifecycle  = Logger(subsystem: subsystem, category: "lifecycle")

    private static var threshold: LogLevel { AppConfig.current.logLevel }

    static func debug(_ logger: Logger, _ message: String) {
        guard threshold <= .debug else { return }
        logger.debug("\(message, privacy: .public)")
    }

    static func info(_ logger: Logger, _ message: String) {
        guard threshold <= .info else { return }
        logger.info("\(message, privacy: .public)")
    }

    static func error(_ logger: Logger, _ message: String) {
        guard threshold <= .error else { return }
        logger.error("\(message, privacy: .public)")
    }

    /// A note identifier, safe to log: identity without content.
    static func tag(_ id: UUID) -> String {
        String(id.uuidString.prefix(8))
    }
}
