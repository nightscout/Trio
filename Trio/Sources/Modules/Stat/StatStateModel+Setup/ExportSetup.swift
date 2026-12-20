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
    func prepareGlucoseDistributionExportData(for interval: StatsTimeIntervalWithToday) async -> GlucoseDistributionExportData {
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
    func preparePercentileExportData(for interval: StatsTimeIntervalWithToday) async -> GlucosePercentileExportData {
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
    func prepareGlucosePercentileByDayExportData(for interval: StatsTimeInterval) async -> GlucosePercentileByDayExportData {
        let widened = StatsTimeIntervalWithToday(rawValue: interval.rawValue) ?? .month
        let ids = await fetchGlucose(for: widened)
        let dates = Self.dayArray(from: interval.periodStart, to: Date())
        let dailyStats = await calculateDailyPercentileStats(for: dates, glucoseIDs: ids)

        return GlucosePercentileByDayExportData(dailyStats: dailyStats)
    }

    /// Glucose Distribution by Day PDF data.
    struct GlucoseDistributionByDayExportData {
        let dailyStats: [GlucoseDailyDistributionStats]
    }

    /// Per-day distribution data for the export range.
    func prepareGlucoseDistributionByDayExportData(for interval: StatsTimeInterval) async -> GlucoseDistributionByDayExportData {
        let widened = StatsTimeIntervalWithToday(rawValue: interval.rawValue) ?? .month
        let ids = await fetchGlucose(for: widened)
        let dates = Self.dayArray(from: interval.periodStart, to: Date())
        let dailyStats = await calculateDailyDistributionStats(
            for: dates,
            glucoseIDs: ids,
            highLimit: highLimit,
            timeInRangeType: timeInRangeType
        )

        return GlucoseDistributionByDayExportData(dailyStats: dailyStats)
    }

    struct DailyGlucosePoint: Identifiable {
        let secondsOfDay: Double
        let value: Double
        var id: Double { secondsOfDay }
    }

    struct DailyGlucoseProfile {
        let segments: [[DailyGlucosePoint]]
    }

    func prepareDailyGlucoseProfilesExportData(for interval: StatsTimeInterval) async -> [Date: DailyGlucoseProfile] {
        let widened = StatsTimeIntervalWithToday(rawValue: interval.rawValue) ?? .month
        let ids = await fetchGlucose(for: widened)
        let readings = await MainActor.run {
            resolveGlucose(ids: ids).compactMap { reading -> (date: Date, value: Double)? in
                guard let date = reading.date else { return nil }
                return (date, Double(reading.glucose))
            }
        }
        return Self.dailyProfiles(from: readings)
    }

    static func dailyProfiles(
        from readings: [(date: Date, value: Double)],
        calendar: Calendar = .current
    ) -> [Date: DailyGlucoseProfile] {
        let bucket: Double = 5 * 60
        let maxGap: Double = 20 * 60

        return Dictionary(grouping: readings) { calendar.startOfDay(for: $0.date) }
            .mapValues { dayReadings in
                guard let dayStart = dayReadings.first.map({ calendar.startOfDay(for: $0.date) }) else {
                    return DailyGlucoseProfile(segments: [])
                }
                let buckets = Dictionary(grouping: dayReadings) { floor($0.date.timeIntervalSince(dayStart) / bucket) }
                let points = buckets.map { key, values in
                    DailyGlucosePoint(
                        secondsOfDay: key * bucket + bucket / 2,
                        value: values.map(\.value).reduce(0, +) / Double(values.count)
                    )
                }
                .sorted { $0.secondsOfDay < $1.secondsOfDay }

                var segments: [[DailyGlucosePoint]] = []
                for point in points {
                    if let last = segments.last?.last, point.secondsOfDay - last.secondsOfDay <= maxGap {
                        segments[segments.count - 1].append(point)
                    } else {
                        segments.append([point])
                    }
                }
                return DailyGlucoseProfile(segments: segments)
            }
    }

    /// Glycemia Risk Index PDF data.
    struct GRIExportData {
        let result: GRICalculator.Result?
    }

    /// GRI for the export range, using the same calculator as the on-screen chart.
    func prepareGRIExportData(for interval: StatsTimeIntervalWithToday) async -> GRIExportData {
        let ids = await fetchGlucose(for: interval)
        let values = await MainActor.run { resolveGlucose(ids: ids).map { Int($0.glucose) } }
        let result = GRICalculator.calculate(glucoseValues: values)

        return GRIExportData(result: result)
    }

    /// Total Daily Dose PDF data.
    struct TDDExportData {
        let stats: [TDDStats]
    }

    /// Filters the loaded TDD stats to the export interval. Hourly stats cover 20 days and
    /// daily stats 3 months, which covers every export range.
    @MainActor func prepareTDDExportData(for interval: StatsTimeInterval) -> TDDExportData {
        let stats = interval == .day
            ? hourlyTDDStats.filter { $0.date >= interval.periodStart }
            : dailyTDDStats.filter { $0.date >= interval.periodStart }

        return TDDExportData(stats: stats)
    }

    /// Bolus Distribution PDF data.
    struct BolusExportData {
        let stats: [BolusStats]
    }

    /// Filters the loaded bolus stats to the export interval.
    @MainActor func prepareBolusExportData(for interval: StatsTimeInterval) -> BolusExportData {
        let stats = interval == .day
            ? hourlyBolusStats.filter { $0.date >= interval.periodStart }
            : dailyBolusStats.filter { $0.date >= interval.periodStart }

        return BolusExportData(stats: stats)
    }

    /// Total Meals PDF data.
    struct MealsExportData {
        let stats: [MealStats]
        let useFPUconversion: Bool
    }

    /// Filters the loaded meal stats to the export interval.
    @MainActor func prepareMealsExportData(for interval: StatsTimeInterval) -> MealsExportData {
        let stats = interval == .day
            ? hourlyMealStats.filter { $0.date >= interval.periodStart }
            : dailyMealStats.filter { $0.date >= interval.periodStart }

        return MealsExportData(stats: stats, useFPUconversion: useFPUconversion)
    }

    /// Looping Performance PDF data.
    struct LoopingExportData {
        let loopStatRecords: [LoopStatRecord]
        let loopStats: [LoopStatsProcessedData]
    }

    /// Loop performance data for the export. Leaves the on-screen chart state untouched.
    func prepareLoopingExportData(for interval: StatsTimeIntervalWithToday) async -> LoopingExportData {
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

    struct HourlyBolus: Identifiable {
        let hour: Int
        let manual: Double
        let smb: Double
        var id: Int { hour }
    }

    struct SummaryExportData {
        let glucose: [GlucoseStored]
        let hourlyStats: [HourlyStats]
        let ranges: GlucoseDailyDistributionStats
        let cgmActive: Double?
        let loopActive: Double?
        let averageTDD: Double?
        let averageTDDBolus: Double?
        let manualBolusPerDay: Double
        let smbPerDay: Double
        let externalBolusPerDay: Double
        let manualBolusCountPerDay: Double
        let bolusByHour: [HourlyBolus]
        let basal: TherapyScheduleExportData
        let insulinSensitivities: TherapyScheduleExportData
        let carbRatios: TherapyScheduleExportData
        let glucoseTargets: TherapyScheduleExportData
    }

    static func slotCoverage(of dates: [Date], from start: Date, to end: Date, slot: TimeInterval = 5 * 60) -> Double? {
        let total = Int((end.timeIntervalSince(start) / slot).rounded(.up))
        guard total > 0 else { return nil }
        let filled = Set(dates.map { Int($0.timeIntervalSince(start) / slot) }.filter { $0 >= 0 && $0 < total })
        return Double(filled.count) / Double(total)
    }

    /// Share of the period covered by loop cycles. A cycle covers the time to the next one
    /// when the gap is at most `maxGap`, otherwise one `cycle`.
    static func loopCoverage(
        of dates: [Date],
        from start: Date,
        to end: Date,
        cycle: TimeInterval = 5 * 60,
        maxGap: TimeInterval = 10 * 60
    ) -> Double? {
        let total = end.timeIntervalSince(start)
        guard total > 0 else { return nil }
        let sorted = dates.filter { $0 >= start && $0 < end }.sorted()
        var covered: TimeInterval = 0
        for (index, date) in sorted.enumerated() {
            let next = index + 1 < sorted.count ? sorted[index + 1] : end
            let gap = next.timeIntervalSince(date)
            covered += gap <= maxGap ? gap : min(cycle, gap)
        }
        return min(covered / total, 1)
    }

    /// Whole calendar days after the day of `start` and before the day of `end`.
    static func fullDays(from start: Date, to end: Date, calendar: Calendar = .current) -> (interval: DateInterval, count: Int)? {
        guard let first = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: start)) else { return nil }
        let last = calendar.startOfDay(for: end)
        guard last > first, let count = calendar.dateComponents([.day], from: first, to: last).day else { return nil }
        return (DateInterval(start: first, end: last), count)
    }

    /// Average TDD and its stored bolus part over days with insulin. Bolus is nil unless every day has it.
    static func averageTDD(of days: [TDDStats]) -> (total: Double, bolus: Double?)? {
        let days = days.filter { $0.amount > 0 }
        guard !days.isEmpty else { return nil }
        let count = Double(days.count)
        let boluses = days.compactMap(\.bolus)
        return (
            days.map(\.amount).reduce(0, +) / count,
            boluses.count == days.count ? boluses.reduce(0, +) / count : nil
        )
    }

    func prepareSummaryExportData(for interval: StatsTimeInterval) async -> SummaryExportData {
        let widened = StatsTimeIntervalWithToday(rawValue: interval.rawValue) ?? .month
        let start = interval.periodStart
        let end = Date()
        let calendar = Calendar.current
        let fullDays = Self.fullDays(from: start, to: end, calendar: calendar)
        let insulinStart = fullDays?.interval.start ?? start
        let insulinEnd = fullDays?.interval.end ?? end
        let days = fullDays.map { Double($0.count) } ?? max(end.timeIntervalSince(start) / 86400, 1)

        let ids = await fetchGlucose(for: widened)
        let hourlyStats = await Self.computeHourlyStats(from: ids)
        let glucose = await resolveGlucose(ids: ids)
        let readings = await MainActor.run {
            glucose.compactMap { reading in reading.date.map { GlucoseReading(value: Int(reading.glucose), date: $0) } }
        }

        var loopDates: [Date] = []
        do {
            let (allLoopIds, failedLoopIds) = try await fetchLoopStatRecords(since: start)
            let failed = Set(failedLoopIds)
            loopDates = await MainActor.run {
                resolveLoopStatRecords(ids: allLoopIds.filter { !failed.contains($0) }).compactMap(\.start)
            }
        } catch {
            debugPrint("\(DebuggingIdentifiers.failed) \(#function) error while fetching loop records: \(error)")
        }

        let boluses = (try? await fetchBolusEntries(
            predicate: NSPredicate(
                format: "pumpEvent.timestamp >= %@ AND pumpEvent.timestamp < %@",
                insulinStart as NSDate,
                insulinEnd as NSDate
            )
        )) ?? []
        let totals = BolusStats(date: insulinStart, entries: boluses)
        let bolusByHour = (0 ..< 24).map { hour in
            let stats = BolusStats(
                date: insulinStart,
                entries: boluses.filter { calendar.component(.hour, from: $0.date) == hour }
            )
            return HourlyBolus(hour: hour, manual: stats.manualBolus / days, smb: stats.smb / days)
        }

        let dailyTDD = await MainActor.run { dailyTDDStats }
        let tdd = fullDays.flatMap { days in
            Self.averageTDD(of: dailyTDD.filter { days.interval.start <= $0.date && $0.date < days.interval.end })
        }

        return SummaryExportData(
            glucose: glucose,
            hourlyStats: hourlyStats,
            ranges: GlucoseDailyDistributionStats.compute(
                date: start,
                readings: readings,
                lowLimit: 70,
                highLimit: 180,
                timeInRangeType: timeInRangeType
            ),
            cgmActive: Self.slotCoverage(of: readings.map(\.date), from: start, to: end),
            loopActive: Self.loopCoverage(of: loopDates, from: start, to: end),
            averageTDD: tdd?.total,
            averageTDDBolus: tdd?.bolus,
            manualBolusPerDay: totals.manualBolus / days,
            smbPerDay: totals.smb / days,
            externalBolusPerDay: totals.external / days,
            manualBolusCountPerDay: Double(boluses.filter(\.isManual).count) / days,
            bolusByHour: bolusByHour,
            basal: prepareTherapyScheduleExportData(for: .basalRates),
            insulinSensitivities: prepareTherapyScheduleExportData(for: .insulinSensitivities),
            carbRatios: prepareTherapyScheduleExportData(for: .carbRatios),
            glucoseTargets: prepareTherapyScheduleExportData(for: .glucoseTargets)
        )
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
