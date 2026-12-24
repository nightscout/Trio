import Foundation
import LoopKit
import Testing

@testable import Trio

/// What Trio sends to Tidepool for basal delivery and site changes.
@Suite("Tidepool Basal Timeline Tests") struct TidepoolBasalTimelineTests {
    typealias Event = ScheduledBasalInference.TimelineEvent

    private let profile = [
        BasalProfileEntry(start: "00:00", minutes: 0, rate: 0.5),
        BasalProfileEntry(start: "12:00", minutes: 720, rate: 0.8)
    ]

    private func time(_ hour: Int, _ minute: Int = 0) -> Date {
        Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date())!
    }

    private func temp(_ start: Date, _ end: Date) -> Event { Event(start: start, end: end, kind: .tempBasal) }

    private func gaps(_ events: [Event], uploadedUntil: Date? = nil, knownUntil: Date) -> [DoseEntry] {
        TidepoolBasalTimeline.gapDoses(
            events: events,
            profile: profile,
            uploadedUntil: uploadedUntil,
            knownUntil: knownUntil,
            insulinType: .lyumjev
        )
    }

    // MARK: - Temp basals

    @Test("A temp too short for a pod pulse uploads no insulin") func testShortTempUploadsDelivery() {
        let dose = TidepoolBasalTimeline.tempBasalDose(
            id: "temp", start: time(9), end: time(9, 5), rate: 0.5, deliveredUnits: 0, insulinType: nil, profile: profile
        )
        #expect(dose.unitsPerHour == 0, "Tidepool totals basal from this rate")
        #expect(dose.deliveredUnits == 0)
        #expect(dose.unit == .units)
    }

    @Test("The uploaded rate adds up to what the pump delivered") func testRateMatchesDelivery() {
        let dose = TidepoolBasalTimeline.tempBasalDose(
            id: "temp", start: time(9), end: time(9, 15), rate: 0.3, deliveredUnits: 0.05, insulinType: nil, profile: profile
        )
        #expect(abs(dose.unitsPerHour - 0.2) < 0.0001)
        #expect(abs(dose.unitsPerHour * dose.duration / 3600 - 0.05) < 0.0001)
    }

    @Test("Without a pump report, delivery is rate times duration") func testInferredDelivery() {
        let dose = TidepoolBasalTimeline.tempBasalDose(
            id: "temp", start: time(9), end: time(9, 30), rate: 1.2, deliveredUnits: nil, insulinType: nil, profile: profile
        )
        #expect(abs((dose.deliveredUnits ?? 0) - 0.6) < 0.0001)
        #expect(abs(dose.unitsPerHour - 1.2) < 0.0001)
    }

    @Test("The suppressed rate is the one scheduled when the temp ran") func testSuppressedRateAtStart() {
        for (hour, rate) in [(9, 0.5), (13, 0.8)] {
            let dose = TidepoolBasalTimeline.tempBasalDose(
                id: "temp", start: time(hour), end: time(hour, 30), rate: 1, deliveredUnits: nil, insulinType: nil,
                profile: profile
            )
            #expect(dose.scheduledBasalRate?.doubleValue(for: .internationalUnitsPerHour) == rate)
        }
    }

    // MARK: - Gaps

    @Test("Scheduled basal fills the gap between temps, split at the profile change") func testGapBetweenTemps() {
        let doses = gaps([temp(time(11), time(11, 30)), temp(time(12, 30), time(13))], knownUntil: time(12, 30))

        #expect(doses.map(\.type) == [.basal, .basal])
        #expect(doses.map(\.startDate) == [time(11, 30), time(12)])
        #expect(doses.map(\.endDate) == [time(12), time(12, 30)])
        #expect(doses.map(\.unitsPerHour) == [0.5, 0.8])
        #expect(doses.allSatisfy { $0.automatic == nil && !$0.isMutable })
    }

    @Test("A suspension uploads as zero delivery, not scheduled basal") func testSuspension() {
        let doses = gaps(
            [
                temp(time(8), time(8, 30)),
                Event(start: time(9), kind: .suspend),
                Event(start: time(10), kind: .resume),
                temp(time(11), time(11, 30))
            ],
            knownUntil: time(11)
        )
        #expect(doses.map(\.type) == [.basal, .suspend, .basal])
        #expect(doses[1].startDate == time(9) && doses[1].endDate == time(10))
        #expect(doses[1].value == 0)
    }

    @Test("An open suspension waits for its resume") func testOpenSuspension() {
        let doses = gaps([temp(time(8), time(8, 30)), Event(start: time(9), kind: .suspend)], knownUntil: time(10))
        #expect(doses.map(\.type) == [.basal])
        #expect(doses.map(\.endDate) == [time(9)])
    }

    @Test("Nothing is claimed past the last pump report") func testStopsAtLastReport() {
        let whileRunning = gaps([temp(time(8), time(8, 30))], knownUntil: time(8))
        let afterwards = gaps([temp(time(8), time(8, 30))], knownUntil: time(9))
        #expect(whileRunning.isEmpty)
        #expect(afterwards.map(\.endDate) == [time(9)])
    }

    @Test("Consecutive uploads neither repeat nor skip a span") func testConsecutiveUploads() {
        let events = [temp(time(8), time(8, 30)), temp(time(11), time(11, 30))]
        let first = gaps(events, knownUntil: time(9))
        let second = gaps(events, uploadedUntil: first.last?.endDate, knownUntil: time(11))
        let third = gaps(events, uploadedUntil: second.last?.endDate, knownUntil: time(11))
        let all = first + second
        #expect(all.map(\.startDate) == [time(8, 30), time(9)])
        #expect(all.map(\.endDate) == [time(9), time(11)])
        #expect(Set(all.map(\.syncIdentifier)).count == all.count)
        #expect(third.isEmpty)
    }

    @Test("A retry after a failed upload reuses its identifiers") func testStableIdentifiers() {
        let events = [temp(time(8), time(8, 30)), temp(time(11), time(11, 30))]
        let attempt = gaps(events, knownUntil: time(11)).map(\.syncIdentifier)
        let retry = gaps(events, knownUntil: time(11)).map(\.syncIdentifier)
        #expect(!attempt.isEmpty)
        #expect(attempt == retry)
    }

    // MARK: - Site changes

    @Test("Site changes become the tubing prime Tidepool shows, rewinds a reservoir change") func testSiteChangeTypes() {
        let events = TidepoolBasalTimeline.siteChangeEvents(from: [
            PumpHistoryEvent(id: "rewind", type: .rewind, timestamp: time(9)),
            PumpHistoryEvent(id: "site", type: .nsSiteChange, timestamp: time(10)),
            PumpHistoryEvent(id: "bolus", type: .bolus, timestamp: time(11), amount: 1)
        ])
        #expect(events.map(\.type) == [.rewind, .prime])
        #expect(events.map(\.date) == [time(9), time(10)])
        #expect(events.allSatisfy { $0.raw != nil }, "Without raw data TidepoolService drops the event")
    }

    @Test("A prime and site change at the same moment are one site change") func testSameMomentOnce() {
        let events = TidepoolBasalTimeline.siteChangeEvents(from: [
            PumpHistoryEvent(id: "b", type: .prime, timestamp: time(10)),
            PumpHistoryEvent(id: "a", type: .nsSiteChange, timestamp: time(10))
        ])
        #expect(events.count == 1)
    }
}
