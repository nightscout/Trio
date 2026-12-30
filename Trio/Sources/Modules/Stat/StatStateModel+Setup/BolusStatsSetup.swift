import CoreData
import Foundation

/// Represents statistical data about bolus insulin for a specific time period
struct BolusStats: Identifiable {
    let id = UUID()
    /// The date representing this time period
    let date: Date
    /// Total manual bolus insulin in units
    let manualBolus: Double
    /// Total SMB insulin in units
    let smb: Double
    /// Total external bolus insulin in units
    let external: Double
}

extension BolusStats {
    init(date: Date, entries: [BolusEntry]) {
        self.init(
            date: date,
            manualBolus: entries.filter(\.isManual).map(\.amount).reduce(0, +),
            smb: entries.filter(\.isSMB).map(\.amount).reduce(0, +),
            external: entries.filter(\.isExternal).map(\.amount).reduce(0, +)
        )
    }
}

struct BolusEntry: Sendable {
    let date: Date
    let amount: Double
    let isSMB: Bool
    let isExternal: Bool

    var isManual: Bool { !isSMB && !isExternal }
}

extension Stat.StateModel {
    /// Sets up bolus statistics by fetching and processing bolus data
    ///
    /// This function:
    /// 1. Fetches hourly and daily bolus statistics asynchronously
    /// 2. Updates the state model with the fetched statistics on the main actor
    /// 3. Calculates and caches initial daily averages
    func setupBolusStats() {
        Task {
            do {
                let (hourly, daily) = try await fetchBolusStats()

                await MainActor.run {
                    self.hourlyBolusStats = hourly
                    self.dailyBolusStats = daily
                }

                // Initially calculate and cache daily averages
                await calculateAndCacheBolusAverages()
            } catch {
                warning(.ui, "Fetching bolus statistics failed", error: error)
            }
        }
    }

    func fetchBolusEntries(predicate: NSPredicate) async throws -> [BolusEntry] {
        let bolusTaskContext = CoreDataStack.shared.newTaskContext()
        bolusTaskContext.name = "StatStateModel.fetchBolusEntries"

        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: BolusStored.self,
            onContext: bolusTaskContext,
            predicate: predicate,
            key: "pumpEvent.timestamp",
            ascending: true,
            batchSize: 100
        )

        return await bolusTaskContext.perform {
            (results as? [BolusStored] ?? []).compactMap { bolus in
                guard let date = bolus.pumpEvent?.timestamp else { return nil }
                let amount = PumpEventStored.subcutaneousEquivalent(
                    of: bolus.amount?.decimalValue ?? 0,
                    insulinType: bolus.pumpEvent?.insulinType
                )
                return BolusEntry(
                    date: date,
                    amount: amount.doubleValue,
                    isSMB: bolus.isSMB,
                    isExternal: bolus.isExternal
                )
            }
        }
    }

    /// Fetches bolus statistics, grouped by hour (last 20 days) and by day.
    private func fetchBolusStats() async throws -> (hourly: [BolusStats], daily: [BolusStats]) {
        let entries = try await fetchBolusEntries(predicate: NSPredicate.pumpHistoryForStats)
        let calendar = Calendar.current
        let now = Date()
        let twentyDaysAgo = calendar.date(byAdding: .day, value: -20, to: now) ?? now

        let hourlyGrouped = Dictionary(grouping: entries.filter { $0.date >= twentyDaysAgo && $0.date <= now }) { entry in
            calendar.date(from: calendar.dateComponents([.year, .month, .day, .hour], from: entry.date)) ?? now
        }
        let dailyGrouped = Dictionary(grouping: entries) { calendar.startOfDay(for: $0.date) }

        let hourlyStats = hourlyGrouped.keys.sorted().map { BolusStats(date: $0, entries: hourlyGrouped[$0, default: []]) }
        let dailyStats = dailyGrouped.keys.sorted().map { BolusStats(date: $0, entries: dailyGrouped[$0, default: []]) }

        return (hourlyStats, dailyStats)
    }

    /// Calculates and caches the daily averages of bolus insulin
    ///
    /// This function:
    /// 1. Groups bolus statistics by day
    /// 2. Calculates average total, carb and correction bolus for each day
    /// 3. Caches the results for later use
    ///
    /// This only needs to be called once during subscribe.
    private func calculateAndCacheBolusAverages() async {
        let bolusTaskContext = CoreDataStack.shared.newTaskContext()
        bolusTaskContext.name = "StatStateModel.calculateAndCacheBolusAverages"

        let calendar = Calendar.current

        // Calculate averages in context
        let dailyAverages = await bolusTaskContext.perform { [dailyBolusStats] in
            // Group by days
            let groupedByDay = Dictionary(grouping: dailyBolusStats) { stat in
                calendar.startOfDay(for: stat.date)
            }

            // Calculate averages for each day
            var averages: [Date: (Double, Double, Double)] = [:]
            for (day, stats) in groupedByDay {
                let total = stats.reduce((0.0, 0.0, 0.0)) { acc, stat in
                    (acc.0 + stat.manualBolus, acc.1 + stat.smb, acc.2 + stat.external)
                }
                let count = Double(stats.count)
                averages[day] = (total.0 / count, total.1 / count, total.2 / count)
            }
            return averages
        }

        // Update cache on main thread
        await MainActor.run {
            self.bolusAveragesCache = dailyAverages
        }
    }

    /// Returns the average bolus values for the given date range from the cache
    /// - Parameter range: The days to average
    /// - Returns: The average manual, SMB and external bolus per day
    func getCachedBolusAverages(for range: Range<Date>) -> (manual: Double, smb: Double, external: Double) {
        calculateBolusAveragesForDateRange(range)
    }

    /// Calculates the average bolus values for a given date range
    /// - Parameter range: The days to average
    /// - Returns: The average manual, SMB and external bolus per day
    func calculateBolusAveragesForDateRange(_ range: Range<Date>) -> (manual: Double, smb: Double, external: Double) {
        // Filter cached values to only include those within the date range
        let relevantStats = bolusAveragesCache.filter { date, _ in range.contains(date) }

        // Return zeros if no data exists for the range
        guard !relevantStats.isEmpty else { return (0, 0, 0) }

        // Calculate total bolus across all days
        let total = relevantStats.values.reduce((0.0, 0.0, 0.0)) { acc, avg in
            (acc.0 + avg.0, acc.1 + avg.1, acc.2 + avg.2)
        }

        // Calculate averages by dividing totals by number of days
        let count = Double(relevantStats.count)

        return (total.0 / count, total.1 / count, total.2 / count)
    }
}

/// Extension to convert Decimal to Double
private extension Decimal {
    var doubleValue: Double {
        NSDecimalNumber(decimal: self).doubleValue
    }
}
