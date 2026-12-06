import Foundation

/// What a pump manager can tell Trio beyond the LoopKit contract.
///
/// Every member has a default, so a manager answers what it knows and a new
/// member breaks no manager that already conforms.
protocol TrioPumpCapabilities {
    /// The rates a *scheduled* basal takes, when they differ from the rates a
    /// temp basal takes.
    var supportedScheduledBasalRates: [Double]? { get }

    /// How far the running command has got. Nil when nothing runs.
    var pumpCommandProgress: PumpCommandProgress? { get async }

    /// True when cancelling a temp basal puts the pump back on its own
    /// schedule.
    var basalFallsBackOnCancel: Bool { get }

    /// When the running history read started. Nil when no read runs.
    func historySyncStartedAt() async -> Date?
}

extension TrioPumpCapabilities {
    var supportedScheduledBasalRates: [Double]? { nil }
    var pumpCommandProgress: PumpCommandProgress? { get async { nil } }
    var basalFallsBackOnCancel: Bool { false }
    func historySyncStartedAt() async -> Date? { nil }
}

/// How far a command has got, in exchanges rather than in percent: the total
/// is unknown until the pump answers.
struct PumpCommandProgress: Equatable {
    let startedAt: Date
    let steps: Int
}
