import AppIntents
import Foundation
import Intents
import LoopKit
import Swinject

/// `DeviceCatalog.defaultAllowedInsulinTypes` for Shortcuts, which needs its own literal cases.
enum ExternalInsulinType: String, AppEnum {
    case apidra
    case humalog
    case novolog
    case fiasp
    case lyumjev

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Insulin Type")

    static var caseDisplayRepresentations: [ExternalInsulinType: DisplayRepresentation] = [
        .apidra: "Apidra",
        .humalog: "Humalog",
        .novolog: "Novolog",
        .fiasp: "Fiasp",
        .lyumjev: "Lyumjev"
    ]

    var insulinType: InsulinType? { InsulinType(identifier: rawValue) }
}

struct BolusIntent: AppIntent {
    // Title of the action in the Shortcuts app
    static var title = LocalizedStringResource("Enact Bolus")

    // Description of the action in the Shortcuts app
    static var description = IntentDescription(.init("Allow to send a bolus to the app"))

    @Parameter(
        title: LocalizedStringResource("Amount"),
        description: LocalizedStringResource("Bolus amount in U"),
        controlStyle: .field,
        /// The 200 upperBound does nothing here, the true max is set based on pump max
        /// An upperBound is specificed so that we can usethe lowerBound of 0, which ensures no negatives are allowed
        /// A preferred approach would be to just block negatives and not specify an upperBound here, since it is implemented elsewhere
        inclusiveRange: (lowerBound: 0, upperBound: 200),
        requestValueDialog: IntentDialog(
            stringLiteral: String(
                localized:
                "Bolus amount (units of insulin)?"
            )
        )
    ) var bolusQuantity: Double

    @Parameter(
        title: LocalizedStringResource("External Insulin"),
        description: LocalizedStringResource("If toggled, Insulin will be added to IOB but it will not be delivered"),
        default: false,
        requestValueDialog: IntentDialog(stringLiteral: String(localized: "External Insulin?"))
    ) var externalInsulin: Bool

    @Parameter(
        title: LocalizedStringResource("Insulin Type"),
        description: LocalizedStringResource(
            "Type of the external insulin. Left empty, Trio uses the type of the insulin in your pump."
        )
    ) var insulinType: ExternalInsulinType?

    @Parameter(
        title: LocalizedStringResource("Confirm Before applying"),
        description: LocalizedStringResource("If toggled, you will need to confirm before applying."),
        default: true
    ) var confirmBeforeApplying: Bool

    static var parameterSummary: some ParameterSummary {
        When(\.$externalInsulin, .equalTo, true, {
            Summary("Log external insulin bolus \(\.$bolusQuantity) U") {
                \.$externalInsulin
                \.$insulinType
                \.$confirmBeforeApplying
            }
        }, otherwise: {
            When(\.$confirmBeforeApplying, .equalTo, true, {
                Summary("Applying \(\.$bolusQuantity) U") {
                    \.$externalInsulin
                    \.$confirmBeforeApplying
                }
            }, otherwise: {
                Summary("Immediately applying \(\.$bolusQuantity) U") {
                    \.$externalInsulin
                    \.$confirmBeforeApplying
                }
            })
        })
    }

    @MainActor func perform() async throws -> some ProvidesDialog {
        do {
            let amount: Double = bolusQuantity

            let bolusFormatted = amount.formatted()
            let externalType = externalInsulin ? insulinType?.insulinType : nil
            if confirmBeforeApplying {
                let confirmation = if let externalType {
                    String(localized: "Are you sure to log \(bolusFormatted) U of \(externalType.brandName) as external insulin?")
                } else if externalInsulin {
                    String(localized: "Are you sure to log \(bolusFormatted) U of external insulin?")
                } else {
                    String(localized: "Are you sure to bolus \(bolusFormatted) U of insulin?")
                }
                try await requestConfirmation(
                    result: .result(
                        dialog: IntentDialog(stringLiteral: confirmation)
                    )
                )
            }
            if externalInsulin {
                let finalExternalBolusDisplay = try await BolusIntentRequest().bolusExternal(amount, insulinType: externalType)
                return .result(
                    dialog: IntentDialog(stringLiteral: finalExternalBolusDisplay)
                )
            } else {
                let finalBolusDisplay = try await BolusIntentRequest().bolus(amount)
                return .result(
                    dialog: IntentDialog(stringLiteral: finalBolusDisplay)
                )
            }
        } catch {
            throw error
        }
    }
}
