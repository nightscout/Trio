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

extension InsulinModelSnapshot {
    var insulinType: InsulinType? { typeIdentifier.flatMap(InsulinType.init(identifier:)) }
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

    /// Subcutaneous insulin model of this type; nil where none applies (afrezza is inhaled).
    var insulinCurve: InsulinCurve? {
        switch self {
        case .apidra,
             .humalog,
             .novolog:
            return .rapidActing
        case .fiasp,
             .lyumjev:
            return .ultraRapid
        case .afrezza:
            return nil
        }
    }

    /// Value Loop writes under its insulin type metadata key; LoopKit keeps it internal.
    var healthKitRepresentation: String {
        switch self {
        case .novolog: return "Novolog"
        case .humalog: return "Humalog"
        case .apidra: return "Apidra"
        case .fiasp: return "Fiasp"
        case .lyumjev: return "Lyumjev"
        case .afrezza: return "Afrezza"
        }
    }

    init?(identifier: String) {
        guard let match = InsulinType.allCases.first(where: { $0.identifier == identifier }) else { return nil }
        self = match
    }
}
