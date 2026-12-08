import CoreData
import Foundation
import SwiftUI

extension Stat.StateModel {
    /// Glucose Distribution PDF data for an interval, independent of the on-screen selection.
    struct GlucoseDistributionExportData {
        let glucose: [GlucoseStored]
        let rangeStats: [GlucoseRangeStats]
    }

    /// Device and algorithm details for the PDF header.
    struct ReportMetadata {
        struct Hardware {
            let cgmName: String
            let pumpName: String
            let iPhoneType: String
        }

        struct Software {
            let trioVersion: String
            let buildDate: String
        }

        struct ImportantSettings {
            let dynamicISFEnabled: Bool
            let smbEnabled: Bool
            let uamEnabled: Bool
            let closedLoopActive: Bool
        }

        let hardware: Hardware
        let software: Software
        let importantSettings: ImportantSettings
    }

    /// Glucose distribution data for the export. Leaves the on-screen chart state untouched.
    func prepareGlucoseDistributionExportData(for interval: StatsTimeIntervalWithCustom) async -> GlucoseDistributionExportData {
        let ids = await fetchGlucose(for: interval)
        let glucose = await resolveGlucose(ids: ids)
        let rangeStats = await Self.computeGlucoseRangeStats(from: ids, timeInRangeType: timeInRangeType)

        return GlucoseDistributionExportData(glucose: glucose, rangeStats: rangeStats)
    }

    /// Glucose Percentile (AGP) PDF data.
    struct GlucosePercentileExportData {
        let glucose: [GlucoseStored]
        let hourlyStats: [HourlyStats]
    }

    /// Hourly percentile data for the export, independent of the on-screen interval.
    func preparePercentileExportData(for interval: StatsTimeIntervalWithCustom) async -> GlucosePercentileExportData {
        let ids = await fetchGlucose(for: interval)
        let glucose = await resolveGlucose(ids: ids)
        let hourlyStats = await Self.computeHourlyStats(from: ids)

        return GlucosePercentileExportData(glucose: glucose, hourlyStats: hourlyStats)
    }

    /// Glucose Percentile by Day PDF data.
    struct GlucosePercentileByDayExportData {
        let dailyStats: [GlucoseDailyPercentileStats]
    }

    /// Per-day percentile data for the export range.
    func prepareGlucosePercentileByDayExportData(for interval: StatsTimeIntervalWithCustom) async
        -> GlucosePercentileByDayExportData
    {
        let ids = await fetchGlucose(for: interval)
        let dailyStats = await calculateDailyPercentileStats(for: exportDays(for: interval), glucoseIDs: ids)

        return GlucosePercentileByDayExportData(dailyStats: dailyStats)
    }

    /// Glucose Distribution by Day PDF data.
    struct GlucoseDistributionByDayExportData {
        let dailyStats: [GlucoseDailyDistributionStats]
    }

    /// Per-day distribution data for the export range.
    func prepareGlucoseDistributionByDayExportData(for interval: StatsTimeIntervalWithCustom) async
        -> GlucoseDistributionByDayExportData
    {
        let ids = await fetchGlucose(for: interval)
        let dailyStats = await calculateDailyDistributionStats(
            for: exportDays(for: interval),
            glucoseIDs: ids,
            highLimit: highLimit,
            timeInRangeType: timeInRangeType
        )

        return GlucoseDistributionByDayExportData(dailyStats: dailyStats)
    }

    /// Glycemia Risk Index PDF data.
    struct GRIExportData {
        let result: GRICalculator.Result?
    }

    /// GRI for the export range, using the same calculator as the on-screen chart.
    func prepareGRIExportData(for interval: StatsTimeIntervalWithCustom) async -> GRIExportData {
        let ids = await fetchGlucose(for: interval)
        let glucose = await resolveGlucose(ids: ids)
        let result = GRICalculator.calculate(glucoseValues: glucose.map { Int($0.glucose) })

        return GRIExportData(result: result)
    }

    /// Total Daily Dose PDF data.
    struct TDDExportData {
        let stats: [TDDStats]
    }

    /// Filters the loaded TDD stats to the export interval. Hourly stats cover 20 days and
    /// daily stats 3 months, so a single picked day older than 20 days exports empty.
    @MainActor func prepareTDDExportData(for interval: StatsTimeIntervalWithCustom) -> TDDExportData {
        let window = exportWindow(for: interval)
        let stats = exportChartInterval(for: interval) == .day ? hourlyTDDStats : dailyTDDStats

        return TDDExportData(stats: stats.filter { $0.date >= window.start && $0.date < window.end })
    }

    /// Bolus Distribution PDF data.
    struct BolusExportData {
        let stats: [BolusStats]
    }

    /// Filters the loaded bolus stats to the export interval.
    @MainActor func prepareBolusExportData(for interval: StatsTimeIntervalWithCustom) -> BolusExportData {
        let window = exportWindow(for: interval)
        let stats = exportChartInterval(for: interval) == .day ? hourlyBolusStats : dailyBolusStats

        return BolusExportData(stats: stats.filter { $0.date >= window.start && $0.date < window.end })
    }

    /// Total Meals PDF data.
    struct MealsExportData {
        let stats: [MealStats]
        let useFPUconversion: Bool
    }

    /// Filters the loaded meal stats to the export interval.
    @MainActor func prepareMealsExportData(for interval: StatsTimeIntervalWithCustom) -> MealsExportData {
        let window = exportWindow(for: interval)
        let stats = exportChartInterval(for: interval) == .day ? hourlyMealStats : dailyMealStats

        return MealsExportData(
            stats: stats.filter { $0.date >= window.start && $0.date < window.end },
            useFPUconversion: useFPUconversion
        )
    }

    /// Looping Performance PDF data.
    struct LoopingExportData {
        let loopStatRecords: [LoopStatRecord]
        let loopStats: [LoopStatsProcessedData]
    }

    /// Loop performance data for the export. Leaves the on-screen chart state untouched.
    func prepareLoopingExportData(for interval: StatsTimeIntervalWithCustom) async -> LoopingExportData {
        do {
            let (allLoopIds, failedLoopIds) = try await fetchLoopStatRecords(for: interval)
            let loopStatRecords = await resolveLoopStatRecords(ids: allLoopIds)
            let loopStats = try await getLoopStats(allLoopIds: allLoopIds, failedLoopIds: failedLoopIds, interval: interval)

            return LoopingExportData(loopStatRecords: loopStatRecords, loopStats: loopStats)
        } catch {
            debugPrint("\(DebuggingIdentifiers.failed) \(#function) error while preparing looping export data: \(error)")
            return LoopingExportData(loopStatRecords: [], loopStats: [])
        }
    }

    /// The export's time span, end exclusive: a fixed range ends now, a picked range at the
    /// midnight after its last day (or now, if that's sooner).
    func exportWindow(for interval: StatsTimeIntervalWithCustom) -> (start: Date, end: Date) {
        guard let fixed = StatsTimeInterval(rawValue: interval.rawValue) else { return dateRange(for: interval) }
        return (fixed.periodStart, Date())
    }

    /// The granularity the export charts draw at. A picked range uses the one nearest its length.
    func exportChartInterval(for interval: StatsTimeIntervalWithCustom) -> StatsTimeInterval {
        StatsTimeInterval(rawValue: interval.rawValue) ?? selectedStatsRangeInterval
    }

    private func exportDays(for interval: StatsTimeIntervalWithCustom) -> [Date] {
        let window = exportWindow(for: interval)
        return Self.dayArray(from: window.start, to: window.end.addingTimeInterval(-1))
    }

    /// One `Date` per calendar day from `start` through `end`, inclusive.
    private static func dayArray(from start: Date, to end: Date) -> [Date] {
        let calendar = Calendar.current
        let last = calendar.startOfDay(for: end)
        var current = calendar.startOfDay(for: start)
        var dates: [Date] = []

        while current <= last, dates.count <= 100 { // upper bound guards against malformed ranges
            dates.append(current)
            guard let next = calendar.date(byAdding: .day, value: 1, to: current) else { break }
            current = next
        }

        return dates
    }

    @MainActor private func resolveLoopStatRecords(ids: [NSManagedObjectID]) -> [LoopStatRecord] {
        ids.compactMap { id -> LoopStatRecord? in
            do {
                return try viewContext.existingObject(with: id) as? LoopStatRecord
            } catch {
                debugPrint(
                    "\(DebuggingIdentifiers.failed) \(#function) error while resolving loop stat record for export: \(error)"
                )
                return nil
            }
        }
    }

    /// Device and algorithm details for the PDF header.
    @MainActor func prepareReportMetadata() -> ReportMetadata {
        let cgmName: String
        switch settingsManager.settings.cgm {
        case .plugin:
            cgmName = fetchGlucoseManager.cgmManager?.localizedTitle ?? settingsManager.settings.cgm.displayName
        default:
            cgmName = settingsManager.settings.cgm.displayName
        }

        let preferences = settingsManager.preferences
        let smbEnabled = preferences.enableSMBAlways
            || preferences.enableSMBWithCOB
            || preferences.enableSMBWithTemptarget
            || preferences.enableSMBAfterCarbs

        return ReportMetadata(
            hardware: ReportMetadata.Hardware(
                cgmName: cgmName,
                pumpName: apsManager.pumpName.value,
                iPhoneType: UIDevice.current.marketingName
            ),
            software: ReportMetadata.Software(
                trioVersion: Bundle.main.releaseVersionNumber ?? String(localized: "Unknown"),
                buildDate: BuildDetails.shared.buildDateString ?? String(localized: "Unknown")
            ),
            importantSettings: ReportMetadata.ImportantSettings(
                dynamicISFEnabled: preferences.useNewFormula,
                smbEnabled: smbEnabled,
                uamEnabled: preferences.enableUAM,
                closedLoopActive: settingsManager.settings.dosingMode == .closed
            )
        )
    }

    @MainActor private func resolveGlucose(ids: [NSManagedObjectID]) -> [GlucoseStored] {
        do {
            return try ids.compactMap { try viewContext.existingObject(with: $0) as? GlucoseStored }
        } catch {
            debugPrint("\(DebuggingIdentifiers.failed) \(#function) error while resolving glucose for export: \(error)")
            return []
        }
    }
}

extension Stat.StateModel {
    enum TherapySchedule {
        case basalRates
        case glucoseTargets
        case carbRatios
        case insulinSensitivities
    }

    /// A therapy setting schedule for the PDF export, with values in display units.
    struct TherapyScheduleExportData {
        let schedule: TherapySchedule
        let entries: [TherapyProfileChart.Entry]
        let unit: TherapySettingUnit
        let units: GlucoseUnits
    }

    /// Reads the current schedule from storage. Legacy mmol/L values are converted but not saved.
    func prepareTherapyScheduleExportData(for schedule: TherapySchedule) -> TherapyScheduleExportData {
        let entries: [TherapyProfileChart.Entry]
        let unit: TherapySettingUnit

        switch schedule {
        case .basalRates:
            let profile = storage.retrieve(OpenAPS.Settings.basalProfile, as: [BasalProfileEntry].self)
                ?? [BasalProfileEntry](from: OpenAPS.defaults(for: OpenAPS.Settings.basalProfile))
                ?? []
            entries = profile.map { TherapyProfileChart.Entry(start: TimeInterval($0.minutes * 60), value: $0.rate) }
            unit = .unitPerHour

        case .glucoseTargets:
            let targets = storage.retrieve(OpenAPS.Settings.bgTargets, as: BGTargets.self)
                ?? BGTargets(from: OpenAPS.defaults(for: OpenAPS.Settings.bgTargets))
                ?? BGTargets(units: .mgdL, userPreferredUnits: .mgdL, targets: [])
            let storedInMmolL = targets.units == .mmolL || targets.userPreferredUnits == .mmolL
            entries = targets.targets.map {
                let low = storedInMmolL ? storage.parseSettingIfMmolL(value: $0.low) : $0.low
                return TherapyProfileChart.Entry(start: TimeInterval($0.offset * 60), value: displayValue(low))
            }
            unit = units == .mgdL ? .mgdL : .mmolL

        case .carbRatios:
            let ratios = storage.retrieve(OpenAPS.Settings.carbRatios, as: CarbRatios.self)
                ?? CarbRatios(from: OpenAPS.defaults(for: OpenAPS.Settings.carbRatios))
                ?? CarbRatios(units: .grams, schedule: [])
            entries = ratios.schedule.map { TherapyProfileChart.Entry(start: TimeInterval($0.offset * 60), value: $0.ratio) }
            unit = .gramPerUnit

        case .insulinSensitivities:
            let sensitivities = storage.retrieve(OpenAPS.Settings.insulinSensitivities, as: InsulinSensitivities.self)
                ?? InsulinSensitivities(from: OpenAPS.defaults(for: OpenAPS.Settings.insulinSensitivities))
                ?? InsulinSensitivities(units: .mgdL, userPreferredUnits: .mgdL, sensitivities: [])
            let storedInMmolL = sensitivities.units == .mmolL || sensitivities.userPreferredUnits == .mmolL
            entries = sensitivities.sensitivities.map {
                let isf = storedInMmolL ? storage.parseSettingIfMmolL(value: $0.sensitivity) : $0.sensitivity
                return TherapyProfileChart.Entry(start: TimeInterval($0.offset * 60), value: displayValue(isf))
            }
            unit = units == .mgdL ? .mgdLPerUnit : .mmolLPerUnit
        }

        return TherapyScheduleExportData(
            schedule: schedule,
            entries: entries.sorted { $0.start < $1.start },
            unit: unit,
            units: units
        )
    }

    private func displayValue(_ mgdL: Decimal) -> Decimal {
        units == .mgdL ? mgdL : mgdL.asMmolL
    }
}
