import Foundation
import Testing

@testable import Trio

/// Covers how the basal editor puts a stored schedule on the grids a pump accepts.
@Suite("Basal Profile Editor Mapping") struct BasalProfileEditorMappingTests {
    private let hourly: [TimeInterval] = stride(from: 0.0, to: 86400.0, by: 3600.0).map { $0 }
    private let halfHourly: [TimeInterval] = stride(from: 0.0, to: 86400.0, by: 1800.0).map { $0 }
    private let rates: [Decimal] = stride(from: 0.05, to: 2.0, by: 0.05).map { Decimal($0).rounded(scale: 3) }

    private func entry(minutes: Int, rate: Decimal) -> BasalProfileEntry {
        BasalProfileEntry(start: "", minutes: minutes, rate: rate)
    }

    private func times(_ mapping: BasalProfileEditor.StateModel.Mapping, _ slots: [TimeInterval]) -> [TimeInterval] {
        mapping.items.map { slots[$0.timeIndex] }
    }

    @Test("A schedule already on the pump's grids reports no change") func exactScheduleIsUnchanged() {
        let mapping = BasalProfileEditor.StateModel.mapping(
            for: [entry(minutes: 0, rate: 0.7), entry(minutes: 420, rate: 0.8)],
            rateValues: rates,
            timeValues: hourly
        )
        #expect(mapping.hasUnsupportedTimes == false)
        #expect(mapping.hasUnsupportedRates == false)
        #expect(times(mapping, hourly) == [0, 25200])
    }

    @Test("A half past on an hourly pump takes the nearest hour, not midnight") func halfPastTakesTheNearestHour() {
        let mapping = BasalProfileEditor.StateModel.mapping(
            for: [entry(minutes: 0, rate: 0.7), entry(minutes: 450, rate: 0.8)],
            rateValues: rates,
            timeValues: hourly
        )
        #expect(mapping.hasUnsupportedTimes == true)
        #expect(times(mapping, hourly) == [0, 25200])
    }

    @Test("Two entries in one hour take two slots, in order") func collidingEntriesTakeDifferentSlots() {
        let mapping = BasalProfileEditor.StateModel.mapping(
            for: [
                entry(minutes: 0, rate: 0.7),
                entry(minutes: 420, rate: 0.8),
                entry(minutes: 450, rate: 0.9)
            ],
            rateValues: rates,
            timeValues: hourly
        )
        #expect(mapping.hasUnsupportedTimes == true)
        #expect(times(mapping, hourly) == [0, 25200, 28800])
        #expect(mapping.items.count == 3)
    }

    @Test("Entries keep their order when the stored schedule does not") func entriesAreSorted() {
        let mapping = BasalProfileEditor.StateModel.mapping(
            for: [entry(minutes: 420, rate: 0.8), entry(minutes: 0, rate: 0.7)],
            rateValues: rates,
            timeValues: hourly
        )
        #expect(times(mapping, hourly) == [0, 25200])
        #expect(rates[mapping.items[0].rateIndex] == 0.7)
    }

    @Test("A rate the pump does not have takes the nearest rate it has") func unsupportedRateTakesTheNearestRate() {
        let mapping = BasalProfileEditor.StateModel.mapping(
            for: [entry(minutes: 0, rate: 0.07)],
            rateValues: rates,
            timeValues: halfHourly
        )
        #expect(mapping.hasUnsupportedRates == true)
        #expect(mapping.hasUnsupportedTimes == false)
        #expect(rates[mapping.items[0].rateIndex] == 0.05)
    }

    @Test("An entry is dropped when the schedule has no slot left") func entryWithoutASlotIsDropped() {
        let twoSlots: [TimeInterval] = [0, 3600]
        let mapping = BasalProfileEditor.StateModel.mapping(
            for: [
                entry(minutes: 0, rate: 0.7),
                entry(minutes: 60, rate: 0.8),
                entry(minutes: 120, rate: 0.9)
            ],
            rateValues: rates,
            timeValues: twoSlots
        )
        #expect(mapping.items.count == 2)
        #expect(mapping.hasUnsupportedTimes == true)
    }

    @Test("indexOfTime returns nil when no slot comes after the previous one") func indexOfTimeStopsAtTheEnd() {
        #expect(hourly.indexOfTime(3600, after: nil) == 1)
        #expect(hourly.indexOfTime(0, after: 0) == 1)
        #expect([0.0, 3600.0].indexOfTime(0, after: 1) == nil)
    }
}
