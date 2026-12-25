import Foundation

/// Trio's dosing settings that Tidepool's pumpSettings datum has no field for: the oref preferences, the app
/// settings that change dosing or carb entry, and the override and temp target presets. Uploaded in the
/// controllerSettings datum payload under "algorithmSettings", so anyone reading the data can tell how
/// Trio was configured to dose.
struct TidepoolAlgorithmSettings: Encodable {
    /// Bump when a field is renamed or its meaning changes, so readers can tell versions apart.
    static let currentSchemaVersion = 1

    var schemaVersion = currentSchemaVersion
    var algorithm = "oref"
    /// The oref preferences exactly as Trio passes them to oref (`preferences.json`).
    var preferences: Preferences?
    var trioSettings: DosingSettings
    var overridePresets: [OverridePreset]
    var tempTargetPresets: [TempTargetPreset]

    /// The `TrioSettings` that change dosing or how entered carbs become carbs on board.
    struct DosingSettings: Codable, Equatable {
        var dosingMode: DosingMode
        var smoothGlucose: Bool
        /// Bolus calculator: the share of the recommended bolus it suggests.
        var overrideFactor: Decimal
        var fattyMeals: Bool
        var fattyMealFactor: Decimal
        var sweetMeals: Bool
        var sweetMealFactor: Decimal
        /// Fat and protein conversion to future carbs.
        var useFPUconversion: Bool
        var individualAdjustmentFactor: Decimal
        var minuteInterval: Decimal
        var delay: Decimal
        var allowDilution: Bool
        var insulinConcentration: Decimal
        var maxCarbs: Decimal

        init(_ settings: TrioSettings) {
            dosingMode = settings.dosingMode
            smoothGlucose = settings.smoothGlucose
            overrideFactor = settings.overrideFactor
            fattyMeals = settings.fattyMeals
            fattyMealFactor = settings.fattyMealFactor
            sweetMeals = settings.sweetMeals
            sweetMealFactor = settings.sweetMealFactor
            useFPUconversion = settings.useFPUconversion
            individualAdjustmentFactor = settings.individualAdjustmentFactor
            minuteInterval = settings.minuteInterval
            delay = settings.delay
            allowDilution = settings.allowDilution
            insulinConcentration = settings.insulinConcentration
            maxCarbs = settings.maxCarbs
        }
    }

    /// An override preset with every field that changes dosing. Targets are mg/dL.
    struct OverridePreset: Codable, Equatable {
        var name: String
        var percentage: Double
        var target: Decimal? = nil
        var durationMinutes: Decimal? = nil
        var indefinite = false
        var isfAndCr = false
        var isf = false
        var cr = false
        var smbIsOff = false
        var smbIsScheduledOff = false
        var smbScheduleStartHour: Decimal? = nil
        var smbScheduleEndHour: Decimal? = nil
        var advancedSettings = false
        var smbMinutes: Decimal? = nil
        var uamMinutes: Decimal? = nil
    }

    /// A temp target preset. Targets are mg/dL.
    struct TempTargetPreset: Codable, Equatable {
        var name: String
        var target: Decimal? = nil
        var durationMinutes: Decimal? = nil
        var halfBasalTarget: Decimal? = nil
    }

    /// The JSON object uploaded to Tidepool.
    var dictionary: [String: Any]? {
        guard let data = try? JSONEncoder().encode(self),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        return object.mapValues(Self.nativeValue)
    }

    /// `JSONSerialization` returns numbers as `NSNumber`. TidepoolKit's encoder tries `as Bool` first, which matches
    /// an `NSNumber` of 0 or 1 and would upload it as false or true, so convert to Swift's own types.
    private static func nativeValue(_ value: Any) -> Any {
        switch value {
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue }
            return Int(exactly: number.doubleValue) ?? number.doubleValue
        case let dictionary as [String: Any]:
            return dictionary.mapValues(nativeValue)
        case let array as [Any]:
            return array.map(nativeValue)
        default:
            return value
        }
    }

    /// Canonical bytes for change detection: the same settings always give the same bytes.
    var canonicalData: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)) ?? Data()
    }
}

extension TidepoolAlgorithmSettings {
    /// The override and temp target presets as uploaded. Activating or cancelling a preset, and uploading it to
    /// Nightscout, write `enabled`, `date` and `isUploadedToNS` to the preset's own row. None of those is uploaded,
    /// so they leave this value unchanged.
    struct Presets: Equatable {
        var overrides: [OverridePreset]
        var tempTargets: [TempTargetPreset]

        init(overrides: [OverridePreset], tempTargets: [TempTargetPreset]) {
            self.overrides = overrides
            self.tempTargets = tempTargets
        }

        init(overrides: [OverrideStored], tempTargets: [TempTargetStored]) {
            self.init(overrides: overrides.map(OverridePreset.init), tempTargets: tempTargets.map(TempTargetPreset.init))
        }
    }
}

extension TidepoolAlgorithmSettings.OverridePreset {
    init(_ stored: OverrideStored) {
        self.init(
            name: stored.name ?? "",
            percentage: stored.percentage,
            target: Self.nonZero(stored.target),
            durationMinutes: Self.nonZero(stored.duration),
            indefinite: stored.indefinite,
            isfAndCr: stored.isfAndCr,
            isf: stored.isf,
            cr: stored.cr,
            smbIsOff: stored.smbIsOff,
            smbIsScheduledOff: stored.smbIsScheduledOff,
            smbScheduleStartHour: stored.smbIsScheduledOff ? stored.start as Decimal? : nil,
            smbScheduleEndHour: stored.smbIsScheduledOff ? stored.end as Decimal? : nil,
            advancedSettings: stored.advancedSettings,
            smbMinutes: stored.advancedSettings ? stored.smbMinutes as Decimal? : nil,
            uamMinutes: stored.advancedSettings ? stored.uamMinutes as Decimal? : nil
        )
    }

    private static func nonZero(_ value: NSDecimalNumber?) -> Decimal? {
        guard let value = value as Decimal?, value != 0 else { return nil }
        return value
    }
}

extension TidepoolAlgorithmSettings.TempTargetPreset {
    init(_ stored: TempTargetStored) {
        self.init(
            name: stored.name ?? "",
            target: stored.target as Decimal?,
            durationMinutes: stored.duration as Decimal?,
            halfBasalTarget: stored.halfBasalTarget as Decimal?
        )
    }
}
