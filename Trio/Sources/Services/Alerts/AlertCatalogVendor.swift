import Foundation
import LoopKit

/// Trio's declaration of every alert a device manager may issue. Modeled on
/// LoopKit's `AlertSoundVendor` pattern (static, boot-time, no side effects),
/// but defined in Trio only; LoopKit has no counterpart. Trio uses the union
/// catalog to drive per-alert severity, the Settings UI, and per-alert mute.
protocol AlertCatalogVendor {
    var alertCatalog: [Alert.CatalogEntry] { get }
}

extension Alert {
    /// Cross-plugin canonical key for the Settings UI. Multiple per-plugin
    /// entries with the same concept collapse to a single row.
    enum CatalogConcept: Hashable {
        case occlusion
        case reservoirLow
        case reservoirEmpty
        case pumpBatteryLow
        case pumpBatteryEmpty
        case rileyLinkBatteryLow
        case hardwareFault
        case insulinLimitWarning
        case insulinLimitReached
        case suspendInProgressReminder
        case insulinResumeReminder
        case deviceExpirationReminder
        case deviceExpired
        case deviceShutdownImminent
        case setupIncomplete
        case timeChange
        case pairingFailed
        case userBloodGlucoseReminder
        case basalProfileMismatch
        // Trio-internal pump concepts, emitted by `APSManager` under `trio.aps`.
        case deliveryUncertain
        case bolusFailed
        case manualTempBasalActive
        case pumpCommunication
        // CGM-side concepts. Surface through `TrioAlertManager` via
        // `PluginSource.issueAlert(_:)`.
        case cgmExpiringSoon
        case cgmExpired
        case cgmReplacementNeeded
        case cgmReconnectNeeded
        // Trio-internal "Algorithm" concepts. Emitted by `APSManager` /
        // `NotLoopingMonitor` under the `trio.aps` manager identifier.
        case notLooping
        case algorithmError
        case glucoseDataStale
        // Service concepts. Surface through `TrioAlertManager` via
        // `TidepoolManager.issueAlert(_:)`.
        case tidepoolLoginRequired
        // Trio-internal "Profiles" concepts. Emitted by `TherapyProfileManager`
        // under the `trio.therapyProfiles` manager identifier.
        case profileSwitched
        case scheduledProfileSwitchNotDone
        case profilesNotActivatable
        case therapySettingsNotConfirmed
        /// Plugin-unique alarm that doesn't merge with anything else.
        case unspecified

        /// True for alerts emitted as an escalation ladder.
        /// Exempt from tier-wide dismissal.
        var isEscalationStep: Bool {
            self == .notLooping
        }

        var displayTitle: String {
            switch self {
            case .occlusion: return String(localized: "Occlusion")
            case .reservoirLow: return String(localized: "Reservoir Low")
            case .reservoirEmpty: return String(localized: "Reservoir Empty")
            case .pumpBatteryLow: return String(localized: "Pump Battery Low")
            case .pumpBatteryEmpty: return String(localized: "Pump Battery Empty")
            case .rileyLinkBatteryLow: return String(localized: "RileyLink Battery Low")
            case .hardwareFault: return String(localized: "Pump Fault")
            case .insulinLimitWarning: return String(localized: "Insulin Limit Warning")
            case .insulinLimitReached: return String(localized: "Insulin Limit Reached")
            case .suspendInProgressReminder: return String(localized: "Suspend In Progress")
            case .insulinResumeReminder: return String(localized: "Insulin Resume Reminder")
            case .deviceExpirationReminder: return String(localized: "Device Expiration Reminder")
            case .deviceExpired: return String(localized: "Device Expired")
            case .deviceShutdownImminent: return String(localized: "Device Shutdown Imminent")
            case .setupIncomplete: return String(localized: "Setup Incomplete")
            case .timeChange: return String(localized: "Time Change Detected")
            case .pairingFailed: return String(localized: "Pairing Failed")
            case .userBloodGlucoseReminder: return String(localized: "Blood Glucose Reminder")
            case .basalProfileMismatch: return String(localized: "Basal Profile Mismatch")
            case .deliveryUncertain: return String(localized: "Delivery Uncertain")
            case .bolusFailed: return String(localized: "Bolus Failed")
            case .manualTempBasalActive: return String(localized: "Manual Temp Basal Active")
            case .pumpCommunication: return String(localized: "Pump Communication Error")
            case .cgmExpiringSoon: return String(localized: "CGM Sensor Expires Soon")
            case .cgmExpired: return String(localized: "CGM Sensor Expired")
            case .cgmReplacementNeeded: return String(localized: "Replace CGM Sensor")
            case .cgmReconnectNeeded: return String(localized: "CGM Reconnect Required")
            case .notLooping: return String(localized: "Trio Not Looping")
            case .algorithmError: return String(localized: "Algorithm Error")
            case .glucoseDataStale: return String(localized: "Glucose Data Stale")
            case .tidepoolLoginRequired: return String(localized: "Tidepool Login Required")
            case .profileSwitched: return String(localized: "Profile Switched")
            case .scheduledProfileSwitchNotDone: return String(localized: "Scheduled Switch Not Done")
            case .profilesNotActivatable: return String(localized: "Profiles Need Attention")
            case .therapySettingsNotConfirmed: return String(localized: "Therapy Settings Not Confirmed")
            case .unspecified: return ""
            }
        }
    }

    struct CatalogEntry: Identifiable, Equatable {
        let identifier: Alert.Identifier
        let interruptionLevel: Alert.InterruptionLevel
        /// Plugin's authentic title — surfaces in logs / debug paths.
        let title: String
        /// Soft grouping ("Delivery", "Reservoir", "Hardware", ...).
        let category: String
        /// UI dedupe key — entries sharing a concept collapse to one row.
        let concept: CatalogConcept

        var id: String { identifier.value }

        init(
            identifier: Alert.Identifier,
            interruptionLevel: Alert.InterruptionLevel,
            title: String,
            category: String,
            concept: CatalogConcept
        ) {
            self.identifier = identifier
            self.interruptionLevel = interruptionLevel
            self.title = title
            self.category = category
            self.concept = concept
        }

        init(
            managerIdentifier: String,
            alertIdentifier: Alert.AlertIdentifier,
            interruptionLevel: Alert.InterruptionLevel,
            title: String,
            category: String,
            concept: CatalogConcept
        ) {
            self.init(
                identifier: Alert.Identifier(
                    managerIdentifier: managerIdentifier,
                    alertIdentifier: alertIdentifier
                ),
                interruptionLevel: interruptionLevel,
                title: title,
                category: category,
                concept: concept
            )
        }
    }
}
