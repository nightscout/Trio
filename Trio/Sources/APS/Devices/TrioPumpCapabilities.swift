import Foundation

protocol TrioPumpCapabilities {
    /// LoopKit's `supportedBasalRates` is the set a temp basal takes. A pump
    /// whose schedule takes a wider set has no way to say so.
    var supportedScheduledBasalRates: [Double]? { get }

    func pumpCommandProgress() async -> PumpCommandProgress?
}

extension TrioPumpCapabilities {
    var supportedScheduledBasalRates: [Double]? { nil }
    func pumpCommandProgress() async -> PumpCommandProgress? { nil }
}

/// In exchanges rather than in percent: the total is unknown until the pump
/// answers.
struct PumpCommandProgress: Equatable {
    let startedAt: Date
    let steps: Int
}
