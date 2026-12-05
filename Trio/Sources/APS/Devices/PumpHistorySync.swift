import Foundation

/// A pump manager whose history read can run long enough for the user to notice.
protocol PumpHistorySyncReporting {
    /// When the running read started. Nil when no read runs.
    func historySyncStartedAt() async -> Date?
}
