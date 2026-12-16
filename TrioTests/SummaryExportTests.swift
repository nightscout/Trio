import Foundation
import Testing

@testable import Trio

@Suite("Summary export") struct SummaryExportTests {
    @Test("Range shares use consensus boundaries") func rangeBoundaries() {
        let ranges = Stat.StateModel.GlucoseRangePercentages(
            values: [53, 54, 69, 70, 140, 180, 181, 250, 251, 141],
            tightLow: 70,
            tightHigh: 140
        )
        #expect(ranges.veryLow == 0.1)
        #expect(ranges.low == 0.2)
        #expect(ranges.target == 0.4)
        #expect(ranges.high == 0.2)
        #expect(ranges.veryHigh == 0.1)
        #expect(ranges.tight == 0.2)
    }

    @Test("Empty readings give zero shares") func emptyRanges() {
        let ranges = Stat.StateModel.GlucoseRangePercentages(values: [], tightLow: 70, tightHigh: 140)
        #expect(ranges.target == 0)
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
