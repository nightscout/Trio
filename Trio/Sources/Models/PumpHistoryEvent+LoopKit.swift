import Foundation
import LoopKit

// LoopKit adapter for `EventType`.
//
// Kept out of `PumpHistoryEvent.swift` so that the model itself stays Foundation-only and can be
// compiled by the algorithm package (see `AlgorithmPackage/Package.swift`). Consumed by
// `TidepoolManager`.
extension EventType {
    func mapEventTypeToPumpEventType() -> PumpEventType? {
        switch self {
        case .prime:
            return PumpEventType.prime
        case .pumpResume:
            return PumpEventType.resume
        case .rewind:
            return PumpEventType.rewind
        case .pumpSuspend:
            return PumpEventType.suspend
        case .nsBatteryChange,
             .pumpBattery:
            return PumpEventType.replaceComponent(componentType: .pump)
        case .nsInsulinChange:
            return PumpEventType.replaceComponent(componentType: .reservoir)
        case .nsSiteChange:
            return PumpEventType.replaceComponent(componentType: .infusionSet)
        case .pumpAlarm:
            return PumpEventType.alarm
        default:
            return nil
        }
    }
}

extension PumpEventStored {
    /// `type` holds a raw value such as "PumpSuspend". An alarm keeps its own name in `note`.
    var historyLabel: String {
        if type == EventType.pumpAlarm.rawValue, let note, !note.isEmpty { return note }
        switch type.flatMap(EventType.init(rawValue:)) {
        case .pumpSuspend:
            return String(localized: "Delivery suspended", comment: "Pump event in history")
        case .pumpResume:
            return String(localized: "Delivery resumed", comment: "Pump event in history")
        case .pumpAlarm:
            return String(localized: "Pump alarm", comment: "Pump event in history")
        case .nsBatteryChange,
             .pumpBattery:
            return String(localized: "Battery change", comment: "Pump event in history")
        case .rewind:
            return String(localized: "Piston rewind", comment: "Pump event in history")
        case .prime:
            return String(localized: "Prime", comment: "Pump event in history")
        case .nsSiteChange:
            return String(localized: "Site change", comment: "Pump event in history")
        case .nsInsulinChange:
            return String(localized: "Insulin change", comment: "Pump event in history")
        default:
            return note ?? type ?? String(localized: "Pump event", comment: "Pump event in history")
        }
    }
}

extension InsulinType {
    /// Stable string identity for persistence; raw Int values must not be stored.
    var identifier: String {
        switch self {
        case .novolog: return "novolog"
        case .humalog: return "humalog"
        case .apidra: return "apidra"
        case .fiasp: return "fiasp"
        case .lyumjev: return "lyumjev"
        case .afrezza: return "afrezza"
        }
    }

    init?(identifier: String) {
        guard let match = InsulinType.allCases.first(where: { $0.identifier == identifier }) else { return nil }
        self = match
    }
}
