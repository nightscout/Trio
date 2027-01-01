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

struct PumpCommandProgress: Equatable {
    let startedAt: Date
    let steps: Int
}
