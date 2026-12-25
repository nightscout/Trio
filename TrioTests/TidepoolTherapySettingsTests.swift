import CoreData
import HealthKit
import LoopKit
import Testing
import TidepoolKit

@testable import TidepoolServiceKit
@testable import Trio

// Both Trio and TidepoolServiceKit define mgPerDL,
// causing ambiguity. Name the LoopKit units directly to avoid the conflict.
private let mgPerDL = LoopUnit.milligramsPerDeciliter
private let mmolPerL = LoopUnit.millimolesPerLiter

// MARK: - StoredSettings → Tidepool Datum Tests

/// Tests that verify Trio's StoredSettings correctly converts to Tidepool's pumpSettings datum.
/// These test the REAL TidepoolServiceKit conversion code path.
@Suite("StoredSettings Tidepool Format Tests") struct StoredSettingsTidepoolFormatTests {
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder.tidepool
        encoder.outputFormatting.insert(.prettyPrinted)
        encoder.outputFormatting.insert(.sortedKeys)
        return encoder
    }()

    // MARK: - JSON Format

    @Test("Pump settings JSON contains required fields") func pumpSettingsJSONFormat() {
        let datum = StoredSettings.test.datumPumpSettings(for: "trio-user-123", hostIdentifier: "Trio", hostVersion: "0.6.0")
        let data = try! Self.encoder.encode(datum)
        let json = String(data: data, encoding: .utf8)!

        let requiredFields = [
            "\"type\" : \"pumpSettings\"",
            "\"activeSchedule\" : \"Default\"",
            "\"basalSchedules\"",
            "\"bgTargets\"",
            "\"carbRatios\"",
            "\"insulinSensitivities\"",
            "\"name\" : \"Trio\"",
            "\"version\" : \"0.6.0\""
        ]

        for field in requiredFields {
            #expect(json.contains(field), "Missing required field: \(field)")
        }
    }

    @Test("Pump settings with minimal data") func pumpSettingsWithMinimalData() {
        let datum = StoredSettings.minimal.datumPumpSettings(for: "test-user", hostIdentifier: "Trio", hostVersion: "0.6.0")
        #expect(datum.activeScheduleName == "Default")
        #expect(datum.origin?.name == "Trio")
        #expect(datum.origin?.version == "0.6.0")
    }

    // MARK: - Schedule Naming

    @Test("All schedules use 'Default' name") func scheduleNaming() {
        let datum = StoredSettings.test.datumPumpSettings(for: "test", hostIdentifier: "Trio", hostVersion: "0.6.0")

        #expect(datum.activeScheduleName == "Default")
        #expect(datum.basalRateSchedules?.keys.count == 1)
        #expect(datum.basalRateSchedules?["Default"] != nil)
        #expect(datum.bloodGlucoseTargetSchedules?["Default"] != nil)
        #expect(datum.carbohydrateRatioSchedules?["Default"] != nil)
        #expect(datum.insulinSensitivitySchedules?["Default"] != nil)
    }

    // MARK: - Device Metadata

    @Test("Pump device metadata is included") func pumpDeviceMetadata() {
        let pumpDevice = HKDevice(
            name: "Omnipod", manufacturer: "Insulet", model: "Dash",
            hardwareVersion: "1.0", firmwareVersion: "2.9.0", softwareVersion: nil,
            localIdentifier: "pod-123", udiDeviceIdentifier: nil
        )

        let settings = makeSettings(pumpDevice: pumpDevice)
        let data = try! Self.encoder.encode(
            settings.datumPumpSettings(for: "test", hostIdentifier: "Trio", hostVersion: "0.6.0")
        )
        let json = String(data: data, encoding: .utf8)!

        #expect(json.contains("Omnipod"), "Missing pump device name")
        #expect(json.contains("Insulet"), "Missing pump manufacturer")
    }

    @Test("CGM device metadata is included") func cgmDeviceMetadata() {
        let cgmDevice = HKDevice(
            name: "Dexcom G7", manufacturer: "Dexcom", model: "G7",
            hardwareVersion: nil, firmwareVersion: "1.2.3", softwareVersion: "4.5.6",
            localIdentifier: "CGM123", udiDeviceIdentifier: nil
        )

        let settings = makeSettings(cgmDevice: cgmDevice)
        let datum = settings.datumCGMSettings(for: "test", hostIdentifier: "Trio", hostVersion: "0.6.0")
        let data = try! Self.encoder.encode(datum)
        let json = String(data: data, encoding: .utf8)!

        #expect(json.contains("Dexcom G7"), "Missing CGM device name")
        #expect(json.contains("Dexcom"), "Missing CGM manufacturer")
    }

    // MARK: - Suspend Threshold

    @Test("Suspend threshold value is preserved") func suspendThreshold() {
        let settings = makeSettings(
            suspendThreshold: GlucoseThreshold(unit: mgPerDL, value: 70.0)
        )
        let datum = settings.datumPumpSettings(for: "test", hostIdentifier: "Trio", hostVersion: "0.6.0")

        #expect(datum.bloodGlucoseSafetyLimit == 70, "Suspend threshold value should match")
    }

    @Test("Suspend threshold in mg/dL passes through for mmol/L user") func suspendThresholdMmolLUser() {
        // threshold_setting is always stored in mg/dL even when user displays mmol/L.
        // The adapter creates GlucoseThreshold in mg/dL; TidepoolServiceKit converts internally.
        let settings = makeSettings(
            suspendThreshold: GlucoseThreshold(unit: mgPerDL, value: 70.0),
            bgUnit: mmolPerL
        )
        let datum = settings.datumPumpSettings(for: "test", hostIdentifier: "Trio", hostVersion: "0.6.0")

        #expect(
            datum.bloodGlucoseSafetyLimit == 70,
            "Threshold in mg/dL should pass through correctly regardless of display unit"
        )
    }

    // MARK: - Max Basal / Max Bolus

    @Test("Maximum basal and bolus values are preserved") func maximumValues() {
        let settings = makeSettings(maxBasal: 30.0, maxBolus: 25.0)
        let datum = settings.datumPumpSettings(for: "test", hostIdentifier: "Trio", hostVersion: "0.6.0")

        #expect(datum.basal?.rateMaximum?.value == 30.0, "Max basal should handle high values")
        #expect(datum.bolus?.amountMaximum?.value == 25.0, "Max bolus should handle high values")
    }

    @Test("Minimum basal and bolus values are preserved") func minimumValues() {
        let settings = makeSettings(maxBasal: 0.5, maxBolus: 1.0)
        let datum = settings.datumPumpSettings(for: "test", hostIdentifier: "Trio", hostVersion: "0.6.0")

        #expect(datum.basal?.rateMaximum?.value == 0.5, "Should preserve low max basal")
        #expect(datum.bolus?.amountMaximum?.value == 1.0, "Should preserve low max bolus")
    }

    // MARK: - Unit Conversion

    @Test("mmol/L values are converted to mg/dL by Tidepool") func mmolLUnitConversion() {
        let targetSchedule = GlucoseRangeSchedule(
            rangeSchedule: DailyQuantitySchedule(
                unit: mmolPerL,
                dailyItems: [RepeatingScheduleValue(
                    startTime: 0,
                    value: DoubleRange(minValue: 5.0, maxValue: 6.0)
                )],
                timeZone: .current
            )!,
            override: nil
        )
        let isfSchedule = InsulinSensitivitySchedule(
            unit: mmolPerL,
            dailyItems: [RepeatingScheduleValue(startTime: 0, value: 3.0)],
            timeZone: .current
        )

        let settings = makeSettings(
            glucoseTargetRangeSchedule: targetSchedule,
            insulinSensitivitySchedule: isfSchedule,
            bgUnit: mmolPerL
        )
        let datum = settings.datumPumpSettings(for: "test", hostIdentifier: "Trio", hostVersion: "0.6.0")

        // Tidepool converts to mg/dL (5.0 mmol/L ≈ 90 mg/dL)
        let target = datum.bloodGlucoseTargetSchedules?["Default"]?.first
        #expect(abs((target?.low ?? 0) - 90) <= 1)
        #expect(abs((target?.high ?? 0) - 108) <= 1)

        let isf = datum.insulinSensitivitySchedules?["Default"]?.first
        #expect(abs((isf?.amount ?? 0) - 54) <= 1)
    }

    // MARK: - Insulin Model

    @Test("Insulin model preserves DIA and peak time") func insulinModel() {
        let model = StoredInsulinModel(
            modelType: .rapidAdult,
            delay: .minutes(10),
            actionDuration: .hours(8),
            peakActivity: .minutes(65)
        )
        let settings = makeSettings(insulinModel: model)
        let datum = settings.datumPumpSettings(for: "test", hostIdentifier: "Trio", hostVersion: "0.6.0")

        #expect(datum.insulinModel != nil, "Insulin model should be present")
        #expect(datum.insulinModel?.actionDuration == .hours(8), "DIA should match user setting")
        #expect(datum.insulinModel?.actionPeakOffset == .minutes(65), "Peak time should match user setting")
    }

    @Test("Fiasp insulin model maps correctly") func fiaspInsulinModel() {
        let model = StoredInsulinModel(
            modelType: .fiasp,
            delay: .minutes(10),
            actionDuration: .hours(6),
            peakActivity: .minutes(55)
        )
        let settings = makeSettings(insulinModel: model)
        let datum = settings.datumPumpSettings(for: "test", hostIdentifier: "Trio", hostVersion: "0.6.0")

        #expect(datum.insulinModel?.modelType == .fiasp, "Ultra-rapid should map to fiasp")
        #expect(datum.insulinModel?.actionDuration == .hours(6))
        #expect(datum.insulinModel?.actionPeakOffset == .minutes(55))
    }

    // MARK: - Helpers

    private func makeSettings(
        dosingEnabled: Bool = true,
        glucoseTargetRangeSchedule: GlucoseRangeSchedule? = nil,
        insulinSensitivitySchedule: InsulinSensitivitySchedule? = nil,
        maxBasal: Double? = 5.0,
        maxBolus: Double? = 10.0,
        suspendThreshold: GlucoseThreshold? = nil,
        insulinModel: StoredInsulinModel? = nil,
        cgmDevice: HKDevice? = nil,
        pumpDevice: HKDevice? = nil,
        bgUnit: LoopUnit = mgPerDL
    ) -> StoredSettings {
        let tz = TimeZone(secondsFromGMT: 0)!

        let defaultTarget = GlucoseRangeSchedule(
            rangeSchedule: DailyQuantitySchedule(
                unit: mgPerDL,
                dailyItems: [RepeatingScheduleValue(
                    startTime: 0,
                    value: DoubleRange(minValue: 100.0, maxValue: 110.0)
                )],
                timeZone: tz
            )!,
            override: nil
        )

        let defaultBasal = BasalRateSchedule(
            dailyItems: [RepeatingScheduleValue(startTime: 0, value: 1.0)],
            timeZone: tz
        )!

        let defaultISF = InsulinSensitivitySchedule(
            unit: mgPerDL,
            dailyItems: [RepeatingScheduleValue(startTime: 0, value: 45.0)],
            timeZone: tz
        )!

        let defaultCarb = CarbRatioSchedule(
            unit: .gram,
            dailyItems: [RepeatingScheduleValue(startTime: 0, value: 15.0)],
            timeZone: tz
        )!

        return StoredSettings(
            date: Date(),
            controllerTimeZone: .current,
            dosingEnabled: dosingEnabled,
            glucoseTargetRangeSchedule: glucoseTargetRangeSchedule ?? defaultTarget,
            preMealTargetRange: nil,
            overridePresets: [],
            maximumBasalRatePerHour: maxBasal,
            maximumBolus: maxBolus,
            suspendThreshold: suspendThreshold,
            insulinType: nil,
            defaultRapidActingModel: insulinModel,
            basalRateSchedule: defaultBasal,
            insulinSensitivitySchedule: insulinSensitivitySchedule ?? defaultISF,
            carbRatioSchedule: defaultCarb,
            notificationSettings: nil,
            controllerDevice: nil,
            cgmDevice: cgmDevice,
            pumpDevice: pumpDevice,
            bloodGlucoseUnit: bgUnit,
            syncIdentifier: UUID()
        )
    }
}

// MARK: - Conversion Logic Tests

/// Tests for the conversion math used in BaseTidepoolManager.
/// These verify the patterns used in the real adapter code.
@Suite("BaseTidepoolManager Conversion Tests") struct BaseTidepoolManagerTests {
    // MARK: - Basal Profile Conversion

    @Test("Basal profile minutes convert to seconds") func basalProfileMinutesToSeconds() {
        let entries: [(minutes: Int, expectedSeconds: TimeInterval)] = [
            (0, 0),
            (210, 12600),
            (360, 21600),
            (720, 43200),
            (1125, 67500),
            (1439, 86340)
        ]

        for (minutes, expected) in entries {
            let startTime = TimeInterval(minutes * 60)
            #expect(startTime == expected, "\(minutes) minutes should be \(expected) seconds")
        }
    }

    @Test("Basal profile uses minutes field for start time") func basalProfileUsesMinutesField() {
        let entries = [
            BasalProfileEntry(start: "00:00:00", minutes: 0, rate: 1.0),
            BasalProfileEntry(start: "06:00:00", minutes: 360, rate: 1.5),
            BasalProfileEntry(start: "12:00:00", minutes: 720, rate: 1.25)
        ]

        let items = entries.map { entry in
            RepeatingScheduleValue(
                startTime: TimeInterval(entry.minutes * 60),
                value: Double(entry.rate)
            )
        }
        let schedule = BasalRateSchedule(dailyItems: items, timeZone: .current)

        #expect(schedule != nil)
        #expect(schedule?.items[0].startTime == 0)
        #expect(schedule?.items[1].startTime == 21600)
        #expect(schedule?.items[2].startTime == 43200)
    }

    // MARK: - Carb Ratio Conversion

    @Test("Carb ratio offset converts to seconds") func carbRatioOffsetToSeconds() {
        let entries = [
            CarbRatioEntry(start: "00:00", offset: 0, ratio: 15.0),
            CarbRatioEntry(start: "06:00", offset: 360, ratio: 12.0),
            CarbRatioEntry(start: "12:00", offset: 720, ratio: 10.0)
        ]

        let items = entries.map { entry in
            RepeatingScheduleValue(
                startTime: TimeInterval(entry.offset * 60),
                value: Double(entry.ratio)
            )
        }

        #expect(items[0].startTime == 0)
        #expect(items[1].startTime == 21600)
        #expect(items[2].startTime == 43200)
    }

    // MARK: - ISF Conversion

    @Test("ISF offset converts to seconds") func insulinSensitivityOffsetToSeconds() {
        let entries = [
            InsulinSensitivityEntry(sensitivity: 50.0, offset: 0, start: "00:00"),
            InsulinSensitivityEntry(sensitivity: 45.0, offset: 480, start: "08:00")
        ]

        let items = entries.map { entry in
            RepeatingScheduleValue(
                startTime: TimeInterval(entry.offset * 60),
                value: Double(entry.sensitivity)
            )
        }

        #expect(items[0].startTime == 0)
        #expect(items[1].startTime == 28800, "480 min = 28800 sec")
    }

    // MARK: - BG Target Conversion

    @Test("BG target offset converts to seconds") func bgTargetOffsetToSeconds() {
        let entries = [
            BGTargetEntry(low: 100, high: 110, start: "00:00", offset: 0),
            BGTargetEntry(low: 110, high: 120, start: "22:00", offset: 1320)
        ]

        #expect(TimeInterval(entries[0].offset * 60) == 0)
        #expect(TimeInterval(entries[1].offset * 60) == 79200, "1320 min = 79200 sec")
    }

    @Test("BG target low and high values are preserved") func bgTargetLowHighValues() {
        let entry = BGTargetEntry(low: 90, high: 120, start: "00:00", offset: 0)
        #expect(Double(entry.low) == 90)
        #expect(Double(entry.high) == 120)
    }

    // MARK: - Insulin Model Conversion

    @Test("Preset peak times match expected values when custom peak disabled") func presetPeakTimes() {
        // When useCustomPeakTime is false, should use LoopKit preset defaults
        let rapidAdultPeak = ExponentialInsulinModelPreset.rapidActingAdult.peakActivity
        let fiaspPeak = ExponentialInsulinModelPreset.fiasp.peakActivity

        #expect(rapidAdultPeak == .minutes(75), "rapidActingAdult preset peak should be 75 min")
        #expect(fiaspPeak == .minutes(55), "fiasp preset peak should be 55 min")
    }

    @Test("Custom peak time range boundaries") func customPeakTimeRange() {
        // insulinPeakTime picker: min 35, max 120, step 1 (minutes)
        let minPeak: TimeInterval = .minutes(35)
        let maxPeak: TimeInterval = .minutes(120)

        #expect(minPeak == 2100, "35 minutes = 2100 seconds")
        #expect(maxPeak == 7200, "120 minutes = 7200 seconds")
    }

    @Test("DIA range boundaries") func diaRange() {
        // insulinActionCurve picker: min 5, max 10, step 0.5 (hours)
        let minDIA: TimeInterval = .hours(5)
        let maxDIA: TimeInterval = .hours(10)

        #expect(minDIA == 18000, "5 hours = 18000 seconds")
        #expect(maxDIA == 36000, "10 hours = 36000 seconds")
    }

    // MARK: - Settings Fingerprint

    @Test("Same settings produce the same fingerprint") func fingerprintDeterminism() {
        #expect(fingerprint() == fingerprint())
    }

    @Test("Every uploaded setting changes the fingerprint") func fingerprintChanges() {
        var smbOn = Preferences()
        smbOn.enableSMBAlways = true
        var otherFactor = Preferences()
        otherFactor.adjustmentFactor = 1.1
        let ultraRapid = StoredInsulinModel(modelType: .fiasp, delay: 600, actionDuration: .hours(6), peakActivity: .minutes(55))

        let fingerprints = [
            fingerprint(),
            fingerprint(maxBasal: 6),
            fingerprint(dosingMode: .open),
            fingerprint(preferences: smbOn),
            fingerprint(preferences: otherFactor),
            fingerprint(insulinModel: ultraRapid),
            fingerprint(overridePresetPercentages: [80]),
            fingerprint(overridePresetPercentages: [90])
        ]
        #expect(Set(fingerprints).count == fingerprints.count, "Each change should give a distinct fingerprint")
    }

    // MARK: - Algorithm Settings Payload

    @Test("Algorithm settings carry the oref preferences under their oref names") func algorithmSettingsPayload() throws {
        var preferences = Preferences()
        preferences.useNewFormula = true
        preferences.adjustmentFactor = 0.8
        preferences.enableSMBAlways = true
        let settings = algorithmSettings(preferences: preferences, overridePresetPercentages: [80])
        let dictionary = try #require(settings.dictionary)

        #expect(dictionary["schemaVersion"] as? Int == TidepoolAlgorithmSettings.currentSchemaVersion)
        #expect(dictionary["algorithm"] as? String == "oref")
        let prefs = try #require(dictionary["preferences"] as? [String: Any])
        #expect(prefs["useNewFormula"] as? Bool == true)
        #expect(prefs["enableSMB_always"] as? Bool == true)
        #expect((prefs["adjustmentFactor"] as? NSNumber)?.doubleValue == 0.8)
        let trio = try #require(dictionary["trioSettings"] as? [String: Any])
        #expect(trio["dosingMode"] as? String == DosingMode.closed.rawValue)
        let presets = try #require(dictionary["overridePresets"] as? [[String: Any]])
        #expect(presets.count == 1)
        #expect((presets[0]["percentage"] as? NSNumber)?.doubleValue == 80)
        #expect(presets[0]["smbIsOff"] as? Bool == false)
    }

    @Test("Settings equal to 0 or 1 upload as numbers, not booleans") func algorithmSettingsZeroAndOneStayNumbers() throws {
        var preferences = Preferences()
        preferences.adjustmentFactor = 1
        preferences.maxIOB = 0
        preferences.enableUAM = true
        preferences.enableSMBAlways = false
        var settings = algorithmSettings(preferences: preferences)
        settings.overridePresets = [TidepoolAlgorithmSettings.OverridePreset(
            name: "Night",
            percentage: 100,
            smbIsScheduledOff: true,
            smbScheduleStartHour: 0,
            smbScheduleEndHour: 1
        )]

        // Encode as TidepoolKit does for the upload: its encoder is where a 1 could become true.
        let data = try JSONEncoder().encode(TDictionary(try #require(settings.dictionary)))
        let json = try #require(String(data: data, encoding: .utf8))

        #expect(json.contains("\"schemaVersion\":1,") || json.contains("\"schemaVersion\":1}"))
        for field in ["\"adjustmentFactor\":1", "\"max_iob\":0", "\"smbScheduleStartHour\":0", "\"smbScheduleEndHour\":1"] {
            #expect(json.contains(field), "\(field) missing")
        }
        for field in ["\"enableUAM\":true", "\"enableSMB_always\":false", "\"smbIsScheduledOff\":true"] {
            #expect(json.contains(field), "\(field) missing")
        }
    }

    // MARK: - Helpers

    private func algorithmSettings(
        preferences: Preferences = Preferences(),
        overridePresetPercentages: [Double] = []
    ) -> TidepoolAlgorithmSettings {
        var trioSettings = TrioSettings()
        trioSettings.dosingMode = .closed
        let presets = overridePresetPercentages.map {
            TidepoolAlgorithmSettings.OverridePreset(name: "Preset", percentage: $0)
        }
        return TidepoolAlgorithmSettings(
            preferences: preferences,
            trioSettings: TidepoolAlgorithmSettings.DosingSettings(trioSettings),
            overridePresets: presets,
            tempTargetPresets: []
        )
    }

    private func fingerprint(
        maxBasal: Decimal = 5,
        dosingMode: DosingMode = .closed,
        preferences: Preferences = Preferences(),
        insulinModel: StoredInsulinModel? = nil,
        overridePresetPercentages: [Double] = []
    ) -> String {
        BaseTidepoolManager.settingsFingerprint(
            basalProfile: [BasalProfileEntry(start: "00:00", minutes: 0, rate: 1.0)],
            carbRatios: CarbRatios(units: .grams, schedule: [CarbRatioEntry(start: "00:00", offset: 0, ratio: 15)]),
            insulinSensitivities: InsulinSensitivities(
                units: .mgdL,
                userPreferredUnits: .mgdL,
                sensitivities: [InsulinSensitivityEntry(sensitivity: 50, offset: 0, start: "00:00")]
            ),
            bgTargets: BGTargets(
                units: .mgdL,
                userPreferredUnits: .mgdL,
                targets: [BGTargetEntry(low: 100, high: 110, start: "00:00", offset: 0)]
            ),
            pumpSettings: PumpSettings(insulinActionCurve: 10, maxBolus: 10, maxBasal: maxBasal),
            preferences: preferences,
            dosingMode: dosingMode,
            units: .mgdL,
            insulinType: .humalog,
            insulinModel: insulinModel,
            algorithmSettings: algorithmSettings(preferences: preferences, overridePresetPercentages: overridePresetPercentages)
        )
    }
}

// MARK: - Test Fixtures

private extension StoredSettings {
    static var test: StoredSettings {
        let tz = TimeZone(secondsFromGMT: 0)!

        let pumpDevice = HKDevice(
            name: "Omnipod", manufacturer: "Insulet", model: "Dash",
            hardwareVersion: "1.0", firmwareVersion: "2.9.0", softwareVersion: nil,
            localIdentifier: "pod-serial-123", udiDeviceIdentifier: nil
        )

        return StoredSettings(
            date: Date(),
            controllerTimeZone: TimeZone(identifier: "America/Los_Angeles")!,
            dosingEnabled: true,
            glucoseTargetRangeSchedule: GlucoseRangeSchedule(
                rangeSchedule: DailyQuantitySchedule(
                    unit: mgPerDL,
                    dailyItems: [RepeatingScheduleValue(startTime: 0, value: DoubleRange(minValue: 100.0, maxValue: 110.0))],
                    timeZone: tz
                )!,
                override: nil
            ),
            preMealTargetRange: nil,
            overridePresets: [],
            maximumBasalRatePerHour: 5.0,
            maximumBolus: 10.0,
            suspendThreshold: nil,
            insulinType: .humalog,
            defaultRapidActingModel: nil,
            basalRateSchedule: BasalRateSchedule(dailyItems: [
                RepeatingScheduleValue(startTime: 0, value: 1.0),
                RepeatingScheduleValue(startTime: 21600, value: 1.5),
                RepeatingScheduleValue(startTime: 43200, value: 1.25),
                RepeatingScheduleValue(startTime: 64800, value: 1.0)
            ], timeZone: tz)!,
            insulinSensitivitySchedule: InsulinSensitivitySchedule(
                unit: mgPerDL,
                dailyItems: [RepeatingScheduleValue(startTime: 0, value: 45.0)],
                timeZone: tz
            )!,
            carbRatioSchedule: CarbRatioSchedule(
                unit: .gram,
                dailyItems: [RepeatingScheduleValue(startTime: 0, value: 15.0)],
                timeZone: tz
            )!,
            notificationSettings: nil,
            controllerDevice: nil,
            cgmDevice: nil,
            pumpDevice: pumpDevice,
            bloodGlucoseUnit: mgPerDL,
            syncIdentifier: UUID()
        )
    }

    static var minimal: StoredSettings {
        let tz = TimeZone(secondsFromGMT: 0)!

        return StoredSettings(
            date: Date(),
            controllerTimeZone: .current,
            dosingEnabled: true,
            glucoseTargetRangeSchedule: GlucoseRangeSchedule(
                rangeSchedule: DailyQuantitySchedule(
                    unit: mgPerDL,
                    dailyItems: [RepeatingScheduleValue(startTime: 0, value: DoubleRange(minValue: 100.0, maxValue: 110.0))],
                    timeZone: tz
                )!,
                override: nil
            ),
            preMealTargetRange: nil,
            overridePresets: [],
            maximumBasalRatePerHour: nil,
            maximumBolus: nil,
            suspendThreshold: nil,
            insulinType: nil,
            defaultRapidActingModel: nil,
            basalRateSchedule: BasalRateSchedule(
                dailyItems: [RepeatingScheduleValue(startTime: 0, value: 1.0)],
                timeZone: tz
            )!,
            insulinSensitivitySchedule: InsulinSensitivitySchedule(
                unit: mgPerDL,
                dailyItems: [RepeatingScheduleValue(startTime: 0, value: 45.0)],
                timeZone: tz
            )!,
            carbRatioSchedule: CarbRatioSchedule(
                unit: .gram,
                dailyItems: [RepeatingScheduleValue(startTime: 0, value: 15.0)],
                timeZone: tz
            )!,
            notificationSettings: nil,
            controllerDevice: nil,
            cgmDevice: nil,
            pumpDevice: nil,
            bloodGlucoseUnit: mgPerDL,
            syncIdentifier: UUID()
        )
    }
}

// MARK: - Dose annotation

@Suite("Tidepool dose annotation Tests") struct TidepoolDoseAnnotationTests {
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    private static func trioTempBasal(automatic: Bool?) -> DoseEntry {
        DoseEntry(
            type: .tempBasal,
            startDate: start,
            endDate: start.addingTimeInterval(30 * 60),
            value: 0.5,
            unit: .units,
            decisionId: nil,
            deliveredUnits: 0.5,
            syncIdentifier: "temp-1",
            scheduledBasalRate: LoopQuantity(unit: .internationalUnitsPerHour, doubleValue: 0.8),
            insulinType: nil,
            automatic: automatic,
            manuallyEntered: false,
            isMutable: false
        )
    }

    @Test("Empty basal history leaves a Trio temp basal untouched") func emptyBasalHistoryKeepsDose() {
        let dose = Self.trioTempBasal(automatic: true)

        let annotated = [dose].annotated(with: [])

        #expect(annotated.count == 1)
        #expect(annotated[0].syncIdentifier == "temp-1")
        #expect(annotated[0].startDate == dose.startDate)
        #expect(annotated[0].endDate == dose.endDate)
        #expect(annotated[0].deliveredUnits == 0.5)
        #expect(annotated[0].scheduledBasalRate?.doubleValue(for: .internationalUnitsPerHour) == 0.8)
    }

    @Test("Automation history keeps an explicit automatic flag") func automationKeepsExplicitFlag() {
        let dose = Self.trioTempBasal(automatic: true)
        let history = [AbsoluteScheduleValue(startDate: dose.startDate, endDate: dose.endDate, value: false)]

        let overlaid = [dose].overlayAutomationHistory(history)

        #expect(overlaid.count == 1)
        #expect(overlaid[0].automatic == true)
        #expect(overlaid[0].syncIdentifier == "temp-1")
    }

    @Test("A single period over the whole range does not split a dose") func singlePeriodDoesNotSplit() {
        let dose = Self.trioTempBasal(automatic: nil)
        let history = [AbsoluteScheduleValue(startDate: dose.startDate, endDate: dose.endDate, value: true)]

        let overlaid = [dose].overlayAutomationHistory(history)

        #expect(overlaid.count == 1)
        #expect(overlaid[0].automatic == true)
        #expect(overlaid[0].deliveredUnits == 0.5)
    }
}

// MARK: - Preset change detection

/// The preset controllers fire for every write to a preset row, including the `enabled`, `date` and `isUploadedToNS`
/// writes that activating, cancelling and uploading a preset make. Only a change to what is uploaded may schedule a
/// settings upload.
@Suite("Tidepool preset change detection Tests", .serialized) struct TidepoolPresetChangeTests {
    var coreDataStack: CoreDataStack!
    var context: NSManagedObjectContext!

    init() async throws {
        coreDataStack = try await CoreDataStack.createForTests()
        context = coreDataStack.newTaskContext()
    }

    @Test(
        "Activating, cancelling or uploading a preset leaves the uploaded presets unchanged"
    ) func activationLeavesPresetsUnchanged() async throws {
        try await context.perform {
            let (override, tempTarget) = insertPresets(in: context)
            let before = TidepoolAlgorithmSettings.Presets(overrides: [override], tempTargets: [tempTarget])

            // Activation, as AdjustmentsStateModel enacts a preset
            override.enabled = true
            override.date = Date()
            override.isUploadedToNS = false
            tempTarget.enabled = true
            tempTarget.date = Date()
            tempTarget.isUploadedToNS = false
            try context.save()
            #expect(TidepoolAlgorithmSettings.Presets(overrides: [override], tempTargets: [tempTarget]) == before)

            // Nightscout upload, then cancellation
            override.isUploadedToNS = true
            tempTarget.isUploadedToNS = true
            override.enabled = false
            tempTarget.enabled = false
            try context.save()
            #expect(TidepoolAlgorithmSettings.Presets(overrides: [override], tempTargets: [tempTarget]) == before)
        }
    }

    @Test("Editing an override preset changes the uploaded presets", arguments: [
        "name", "percentage", "target", "duration", "indefinite", "isf", "smbIsOff", "smbSchedule", "smbMinutes"
    ]) func overrideEditChangesPresets(field: String) async throws {
        try await context.perform {
            let (override, tempTarget) = insertPresets(in: context)
            let before = TidepoolAlgorithmSettings.Presets(overrides: [override], tempTargets: [tempTarget])
            switch field {
            case "name": override.name = "Exercise 2"
            case "percentage": override.percentage = 70
            case "target": override.target = NSDecimalNumber(value: 140)
            case "duration": override.duration = NSDecimalNumber(value: 90)
            case "indefinite": override.indefinite = true
            case "isf": override.isf = false
            case "smbIsOff": override.smbIsOff = true
            case "smbSchedule": override.smbIsScheduledOff = true
            case "smbMinutes": override.smbMinutes = NSDecimalNumber(value: 60)
            default: Issue.record("unknown field \(field)")
            }
            #expect(TidepoolAlgorithmSettings.Presets(overrides: [override], tempTargets: [tempTarget]) != before)
        }
    }

    @Test("Editing a temp target preset changes the uploaded presets", arguments: [
        "name", "target", "duration", "halfBasalTarget"
    ]) func tempTargetEditChangesPresets(field: String) async throws {
        try await context.perform {
            let (override, tempTarget) = insertPresets(in: context)
            let before = TidepoolAlgorithmSettings.Presets(overrides: [override], tempTargets: [tempTarget])
            switch field {
            case "name": tempTarget.name = "Activity 2"
            case "target": tempTarget.target = NSDecimalNumber(value: 130)
            case "duration": tempTarget.duration = NSDecimalNumber(value: 45)
            case "halfBasalTarget": tempTarget.halfBasalTarget = NSDecimalNumber(value: 140)
            default: Issue.record("unknown field \(field)")
            }
            #expect(TidepoolAlgorithmSettings.Presets(overrides: [override], tempTargets: [tempTarget]) != before)
        }
    }

    @Test("Adding or removing a preset changes the uploaded presets") func presetCountChangesPresets() async throws {
        try await context.perform {
            let (override, tempTarget) = insertPresets(in: context)
            let one = TidepoolAlgorithmSettings.Presets(overrides: [override], tempTargets: [tempTarget])
            let (secondOverride, _) = insertPresets(in: context)
            secondOverride.name = "Sick"
            #expect(TidepoolAlgorithmSettings.Presets(overrides: [override, secondOverride], tempTargets: [tempTarget]) != one)
            #expect(TidepoolAlgorithmSettings.Presets(overrides: [override], tempTargets: []) != one)
        }
    }

    private func insertPresets(in context: NSManagedObjectContext) -> (OverrideStored, TempTargetStored) {
        let override = OverrideStored(context: context)
        override.id = UUID().uuidString
        override.name = "Exercise"
        override.isPreset = true
        override.percentage = 80
        override.target = NSDecimalNumber(value: 120)
        override.duration = NSDecimalNumber(value: 60)
        override.isfAndCr = true
        override.advancedSettings = true
        override.smbMinutes = NSDecimalNumber(value: 30)
        override.enabled = false
        override.isUploadedToNS = true

        let tempTarget = TempTargetStored(context: context)
        tempTarget.id = UUID()
        tempTarget.name = "Activity"
        tempTarget.isPreset = true
        tempTarget.target = NSDecimalNumber(value: 150)
        tempTarget.duration = NSDecimalNumber(value: 60)
        tempTarget.halfBasalTarget = NSDecimalNumber(value: 160)
        tempTarget.enabled = false
        tempTarget.isUploadedToNS = true
        return (override, tempTarget)
    }
}
