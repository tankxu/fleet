import Foundation
import os

/// Where the data layer reports what it did (script ran, exit code, request failed).
///
/// Callers pass only event names, paths, argument vectors and error codes.
/// Secret values never reach this seam: stdin is not part of
/// ``TwinProcessRequest/description`` and token-bearing stdout is never logged.
public protocol TwinAdminLogging: Sendable {
    /// Records one event.
    func log(_ event: String, _ detail: String)
}

/// ``TwinAdminLogging`` to the unified log (subsystem `com.tankxu.fleet.twins`).
public struct TwinOSLogger: TwinAdminLogging {
    private let logger = Logger(subsystem: "com.tankxu.fleet.twins", category: "admin")

    /// Creates the logger.
    public init() {}

    public func log(_ event: String, _ detail: String) {
        logger.info("\(event, privacy: .public) \(detail, privacy: .public)")
    }
}
