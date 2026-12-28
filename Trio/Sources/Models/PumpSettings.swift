import Foundation
import LoopKit

struct PumpSettings: JSON {
    let insulinActionCurve: Decimal
    let maxBolus: Decimal
    let maxBasal: Decimal
}

extension PumpSettings {
    private enum CodingKeys: String, CodingKey {
        case insulinActionCurve = "insulin_action_curve"
        case maxBolus
        case maxBasal
    }
}

extension PumpSettings {
    /// These settings, with the limits of the pump where those are lower.
    /// A higher limit of the pump is ignored, because Trio uses these settings as its own safety limits.
    func limited(by pumpLimits: DeliveryLimits) -> PumpSettings {
        func lower(_ limit: Decimal, _ pumpLimit: Double?) -> Decimal {
            guard let pumpLimit, pumpLimit < Double(limit) else { return limit }
            return Decimal(pumpLimit)
        }

        return PumpSettings(
            insulinActionCurve: insulinActionCurve,
            maxBolus: lower(maxBolus, pumpLimits.maximumBolus?.doubleValue(for: .internationalUnit)),
            maxBasal: lower(maxBasal, pumpLimits.maximumBasalRate?.doubleValue(for: .internationalUnitsPerHour))
        )
    }
}
