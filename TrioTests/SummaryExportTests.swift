import Foundation
import Testing

@testable import Trio

@Suite("Summary export") struct SummaryExportTests {
    private func consensusRanges(_ values: [Int]) -> GlucoseDailyDistributionStats {
        let date = Date()
        return GlucoseDailyDistributionStats.compute(
            date: date,
            readings: values.map { GlucoseReading(value: $0, date: date) },
            lowLimit: 70,
            highLimit: 180,
            timeInRangeType: .timeInTightRange
        )
    }

    @Test("Range shares use consensus boundaries") func rangeBoundaries() {
        let ranges = consensusRanges([53, 54, 69, 70, 140, 180, 181, 250, 251, 141])
        #expect(abs(ranges.veryLowPct - 10) < 0.000001)
        #expect(abs(ranges.lowPct - 20) < 0.000001)
        #expect(abs(ranges.inRangePct - 40) < 0.000001)
        #expect(abs(ranges.highPct - 20) < 0.000001)
        #expect(abs(ranges.veryHighPct - 10) < 0.000001)
        #expect(abs(ranges.inSmallRangePct - 20) < 0.000001)
    }

    @Test("Consensus low limit applies with extended tight range") func extendedTightRange() {
        let date = Date()
        let ranges = GlucoseDailyDistributionStats.compute(
            date: date,
            readings: [GlucoseReading(value: 65, date: date)],
            lowLimit: 70,
            highLimit: 180,
            timeInRangeType: .timeInNormoglycemia
        )
        #expect(ranges.lowPct == 100)
        #expect(ranges.inRangePct == 0)
        #expect(ranges.inSmallRangePct == 100)
    }

    @Test("Empty readings give zero shares") func emptyRanges() {
        #expect(consensusRanges([]).inRangePct == 0)
    }

    @Test("Coverage counts filled 5-minute slots once") func coverage() throws {
        let start = Date(timeIntervalSince1970: 0)
        let end = start.addingTimeInterval(3600)
        let dates = [0, 60, 120, 600, 1200, 7200].map { start.addingTimeInterval(TimeInterval($0)) }
        let coverage = try #require(Stat.StateModel.slotCoverage(of: dates, from: start, to: end))
        #expect(abs(coverage - 3.0 / 12.0) < 0.000001)
    }

    @Test("Empty period has no coverage") func emptyPeriod() {
        let start = Date()
        #expect(Stat.StateModel.slotCoverage(of: [start], from: start, to: start) == nil)
    }

    @Test("Bolus split keeps manual, SMB and external apart") func bolusSplit() {
        let date = Date()
        let stats = BolusStats(date: date, entries: [
            BolusEntry(date: date, amount: 2, isSMB: false, isExternal: false),
            BolusEntry(date: date, amount: 0.5, isSMB: true, isExternal: false),
            BolusEntry(date: date, amount: 0.3, isSMB: true, isExternal: false),
            BolusEntry(date: date, amount: 1, isSMB: false, isExternal: true)
        ])
        #expect(stats.manualBolus == 2)
        #expect(abs(stats.smb - 0.8) < 0.000001)
        #expect(stats.external == 1)
    }
}
