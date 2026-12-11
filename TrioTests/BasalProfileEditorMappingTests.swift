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

    private func back(_ mapping: BasalProfileEditor.StateModel.Mapping, _ slots: [TimeInterval]) -> [BasalProfileEntry] {
        mapping.items.map { entry(minutes: Int(slots[$0.timeIndex] / 60), rate: rates[$0.rateIndex]) }
    }

    @Test("A half-hour schedule survives a trip through an hourly pump and back") func roundTripKeepsEveryEntry() {
        let stored = [entry(minutes: 0, rate: 0.7), entry(minutes: 450, rate: 0.8), entry(minutes: 1080, rate: 0.9)]
        let onHourly = BasalProfileEditor.StateModel.mapping(for: stored, rateValues: rates, timeValues: hourly)
        #expect(onHourly.hasUnsupportedTimes)
        #expect(times(onHourly, hourly) == [0, 25200, 64800])

        let backOnHalf = BasalProfileEditor.StateModel.mapping(
            for: back(onHourly, hourly),
            rateValues: rates,
            timeValues: halfHourly
        )
        #expect(backOnHalf.hasUnsupportedTimes == false, "an hourly time is a half-hourly time")
        #expect(times(backOnHalf, halfHourly) == [0, 25200, 64800])
        #expect(backOnHalf.items.count == stored.count)
    }

    @Test("An edit made on the hourly pump survives the move back") func roundTripKeepsAnEditMadeBetween() {
        let stored = [entry(minutes: 0, rate: 0.7), entry(minutes: 450, rate: 0.8), entry(minutes: 1080, rate: 0.9)]
        let onHourly = BasalProfileEditor.StateModel.mapping(for: stored, rateValues: rates, timeValues: hourly)
        #expect(times(onHourly, hourly) == [0, 25200, 64800])

        var edited = back(onHourly, hourly)
        edited[1] = entry(minutes: 420, rate: 1.2)

        let backOnHalf = BasalProfileEditor.StateModel.mapping(
            for: edited,
            rateValues: rates,
            timeValues: halfHourly
        )
        #expect(backOnHalf.hasUnsupportedTimes == false)
        #expect(times(backOnHalf, halfHourly) == [0, 25200, 64800])
        #expect(rates[backOnHalf.items[1].rateIndex] == 1.2)
    }

    @Test("A time the hourly pump moved does not return to where it was") func roundTripDoesNotRestoreAMovedTime() {
        let stored = [entry(minutes: 0, rate: 0.7), entry(minutes: 450, rate: 0.8)]
        let onHourly = BasalProfileEditor.StateModel.mapping(for: stored, rateValues: rates, timeValues: hourly)
        let backOnHalf = BasalProfileEditor.StateModel.mapping(
            for: back(onHourly, hourly),
            rateValues: rates,
            timeValues: halfHourly
        )
        #expect(times(backOnHalf, halfHourly) == [0, 25200], "07:30 stays at 07:00 once saved")
    }

    @Test("An entry an hourly pump drops does not come back") func roundTripLosesADroppedEntry() {
        let stored = (0 ..< 25).map { entry(minutes: $0 * 30, rate: 0.7) }
        let onHourly = BasalProfileEditor.StateModel.mapping(for: stored, rateValues: rates, timeValues: hourly)
        #expect(onHourly.items.count == 24, "an hourly pump holds 24 entries")
        #expect(onHourly.hasUnsupportedTimes)

        let backOnHalf = BasalProfileEditor.StateModel.mapping(
            for: back(onHourly, hourly),
            rateValues: rates,
            timeValues: halfHourly
        )
        #expect(backOnHalf.items.count == 24, "the 25th entry is gone for good")
    }

    @Test("A rate an hourly pump does not have does not come back") func roundTripLosesAnUnsupportedRate() {
        let coarse: [Decimal] = [0.5, 1.0, 1.5]
        let stored = [entry(minutes: 0, rate: 0.7)]
        let onCoarse = BasalProfileEditor.StateModel.mapping(for: stored, rateValues: coarse, timeValues: hourly)
        #expect(onCoarse.hasUnsupportedRates)
        #expect(coarse[onCoarse.items[0].rateIndex] == 0.5)

        let backOnFine = BasalProfileEditor.StateModel.mapping(
            for: [entry(minutes: 0, rate: coarse[onCoarse.items[0].rateIndex])],
            rateValues: rates,
            timeValues: hourly
        )
        #expect(backOnFine.hasUnsupportedRates == false)
        #expect(rates[backOnFine.items[0].rateIndex] == 0.5, "the original 0.7 is gone for good")
    }
}

@Suite("Pump Capabilities Tests") struct PumpCapabilitiesTests {
    private struct Plain: TrioPumpCapabilities {}

    private struct Wider: TrioPumpCapabilities {
        var supportedScheduledBasalRates: [Double]? { [0.1, 0.2, 0.3] }
    }

    @Test("A pump that says nothing answers nothing")
    func aSilentPumpAnswersNothing() async {
        #expect(Plain().supportedScheduledBasalRates == nil)
        #expect(await Plain().pumpCommandProgress() == nil)
    }

    @Test("A pump whose schedule takes a wider set says so")
    func aWiderScheduleIsReported() {
        #expect(Wider().supportedScheduledBasalRates == [0.1, 0.2, 0.3])
    }
}

@Suite("Basal Profile Editor Provider Tests") struct BasalProfileEditorProviderTests {
    private typealias Provider = BasalProfileEditor.Provider

    @Test("A pump that names its scheduled rates is believed")
    func theScheduledRatesWin() {
        let rates = Provider.editorRates(scheduled: [0.1, 0.2], supported: [0.5])
        #expect(rates == [0.1, 0.2])
    }

    @Test("A pump that names none falls back on the rates LoopKit gives")
    func theLoopKitRatesAreTheFallback() {
        #expect(Provider.editorRates(scheduled: nil, supported: [0.5]) == [0.5])
    }

    @Test("A zero rate never reaches the editor")
    func aZeroRateIsDropped() {
        #expect(Provider.editorRates(scheduled: [0, 0.1], supported: []) == [0.1])
        #expect(Provider.editorRates(scheduled: nil, supported: [0, 0.3]) == [0.3])
    }

    @Test("A pump with no entry length of its own keeps the editor's half hour")
    func theHalfHourIsTheFallback() {
        #expect(Provider.scheduleEntryDuration(nil) == 30 * 60)
        #expect(Provider.scheduleEntryDuration(3600) == 3600)
    }
}
