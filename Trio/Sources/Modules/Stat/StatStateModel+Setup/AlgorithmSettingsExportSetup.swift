import Foundation

extension Stat.StateModel {
    struct AlgorithmSettingsRow: Equatable {
        let label: String
        let value: String
    }

    struct AlgorithmSettingsGroup: Equatable {
        let title: String
        let rows: [AlgorithmSettingsRow]
    }

    @MainActor func prepareAlgorithmSettingsExportData() -> [AlgorithmSettingsGroup] {
        Self.algorithmSettingsGroups(
            preferences: settingsManager.preferences,
            insulinActionCurve: settingsManager.pumpSettings.insulinActionCurve,
            units: units
        )
    }

    static let defaultInsulinActionCurve: Decimal = 10

    static func algorithmSettingsGroups(
        preferences p: Preferences,
        insulinActionCurve: Decimal,
        units: GlucoseUnits
    ) -> [AlgorithmSettingsGroup] {
        func onOff(_ value: Bool) -> String { value ? String(localized: "On") : String(localized: "Off") }
        func percent(_ value: Decimal) -> String { value.formatted(.wholePercent) }
        func minutes(_ value: Decimal) -> String { "\(value) " + String(localized: "min", comment: "Minutes abbreviation") }
        func row(_ label: String, _ value: String) -> AlgorithmSettingsRow { AlgorithmSettingsRow(label: label, value: value) }

        let autosens = [
            row(String(localized: "Autosens Max"), percent(p.autosensMax)),
            row(String(localized: "Autosens Min"), percent(p.autosensMin)),
            row(String(localized: "Rewind Resets Autosens"), onOff(p.rewindResetsAutosens))
        ]

        var smb = [row(String(localized: "Enable SMB Always"), onOff(p.enableSMBAlways))]
        if !p.enableSMBAlways {
            smb += [
                row(String(localized: "Enable SMB With COB"), onOff(p.enableSMBWithCOB)),
                row(String(localized: "Enable SMB With Temptarget"), onOff(p.enableSMBWithTemptarget)),
                row(String(localized: "Enable SMB After Carbs"), onOff(p.enableSMBAfterCarbs)),
                row(
                    String(localized: "Enable SMB With High Glucose"),
                    p.enableSMB_high_bg ? "> " + p.enableSMB_high_bg_target.formatted(withUnits: units) : onOff(false)
                )
            ]
        }
        smb += [
            row(String(localized: "Allow SMB With High Temptarget"), onOff(p.allowSMBWithHighTemptarget)),
            row(String(localized: "Enable UAM"), onOff(p.enableUAM)),
            row(String(localized: "Max SMB Basal Minutes"), minutes(p.maxSMBBasalMinutes))
        ]
        if p.enableUAM {
            smb.append(row(String(localized: "Max UAM Basal Minutes"), minutes(p.maxUAMSMBBasalMinutes)))
        }
        smb.append(row(String(localized: "Max Allowed Glucose Rise for SMB"), percent(p.maxDeltaBGthreshold)))

        var dynamic: [AlgorithmSettingsRow]
        if p.useNewFormula {
            dynamic = [
                row(
                    String(localized: "Dynamic ISF"),
                    p.sigmoid ? String(localized: "Sigmoid") : String(localized: "Logarithmic")
                ),
                p.sigmoid
                    ? row(String(localized: "Sigmoid Adjustment Factor"), percent(p.adjustmentFactorSigmoid))
                    : row(String(localized: "Adjustment Factor (AF)"), percent(p.adjustmentFactor)),
                row(String(localized: "Weighted Average of TDD"), percent(p.weightPercentage)),
                row(String(localized: "Adjust Basal"), onOff(p.tddAdjBasal))
            ]
        } else {
            dynamic = [row(String(localized: "Dynamic ISF"), onOff(false))]
        }

        let targetBehavior = [
            row(String(localized: "High Temp Target Raises Sensitivity"), onOff(p.highTemptargetRaisesSensitivity)),
            row(String(localized: "Low Temp Target Lowers Sensitivity"), onOff(p.lowTemptargetLowersSensitivity)),
            row(String(localized: "Sensitivity Raises Target"), onOff(p.sensitivityRaisesTarget)),
            row(String(localized: "Resistance Lowers Target"), onOff(p.resistanceLowersTarget)),
            row(String(localized: "Half Basal Exercise Target"), p.halfBasalExerciseTarget.formatted(withUnits: units))
        ]

        let d = Preferences()
        var additionals: [AlgorithmSettingsRow] = []
        func addIfChanged<T: Equatable>(_ value: T, _ defaultValue: T, _ label: String, _ text: String) {
            if value != defaultValue { additionals.append(row(label, text)) }
        }
        addIfChanged(
            p.maxDailySafetyMultiplier, d.maxDailySafetyMultiplier,
            String(localized: "Max Daily Safety Multiplier"), percent(p.maxDailySafetyMultiplier)
        )
        addIfChanged(
            p.currentBasalSafetyMultiplier, d.currentBasalSafetyMultiplier,
            String(localized: "Current Basal Safety Multiplier"), percent(p.currentBasalSafetyMultiplier)
        )
        addIfChanged(
            insulinActionCurve, defaultInsulinActionCurve,
            String(localized: "Duration of Insulin Action"),
            "\(insulinActionCurve) " + String(localized: "hr", comment: "Hours abbreviation")
        )
        if p.useCustomPeakTime {
            additionals.append(row(String(localized: "Use Custom Peak Time"), minutes(p.insulinPeakTime)))
        }
        addIfChanged(p.skipNeutralTemps, d.skipNeutralTemps, String(localized: "Skip Neutral Temps"), onOff(p.skipNeutralTemps))
        addIfChanged(
            p.unsuspendIfNoTemp,
            d.unsuspendIfNoTemp,
            String(localized: "Unsuspend If No Temp"),
            onOff(p.unsuspendIfNoTemp)
        )
        addIfChanged(p.smbDeliveryRatio, d.smbDeliveryRatio, String(localized: "SMB Delivery Ratio"), percent(p.smbDeliveryRatio))
        addIfChanged(p.smbInterval, d.smbInterval, String(localized: "SMB Interval"), minutes(p.smbInterval))
        addIfChanged(
            p.min5mCarbimpact, d.min5mCarbimpact,
            String(localized: "Min 5m Carb Impact"), p.min5mCarbimpact.formatted(withUnits: units)
        )
        addIfChanged(
            p.remainingCarbsFraction, d.remainingCarbsFraction,
            String(localized: "Remaining Carbs Percentage"), percent(p.remainingCarbsFraction)
        )
        addIfChanged(
            p.remainingCarbsCap, d.remainingCarbsCap,
            String(localized: "Remaining Carbs Cap"),
            "\(p.remainingCarbsCap) " + String(localized: "g", comment: "Gram abbreviation")
        )
        addIfChanged(
            p.noisyCGMTargetMultiplier, d.noisyCGMTargetMultiplier,
            String(localized: "Noisy CGM Target Increase"), percent(p.noisyCGMTargetMultiplier)
        )

        var groups = [
            AlgorithmSettingsGroup(title: String(localized: "Autosens"), rows: autosens),
            AlgorithmSettingsGroup(title: String(localized: "Super Micro Bolus (SMB)"), rows: smb),
            AlgorithmSettingsGroup(title: String(localized: "Dynamic Settings"), rows: dynamic),
            AlgorithmSettingsGroup(title: String(localized: "Target Behavior"), rows: targetBehavior)
        ]
        if !additionals.isEmpty {
            groups
                .append(AlgorithmSettingsGroup(title: String(localized: "Additionals (changed from default)"), rows: additionals))
        }
        return groups
    }
}
