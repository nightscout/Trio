import Foundation
import Testing
@testable import Trio

@Suite("Per-Dose Insulin Model Tests") struct PerDoseInsulinModelTests {
    func createProfile(
        dia: Decimal = 6,
        curve: InsulinCurve = .rapidActing,
        useCustomPeakTime: Bool = false,
        insulinPeakTime: Decimal = 0
    ) -> Profile {
        var profile = Profile()
        profile.curve = curve
        profile.useCustomPeakTime = useCustomPeakTime
        profile.insulinPeakTime = insulinPeakTime
        profile.dia = dia
        return profile
    }

    func createTreatment(
        insulin: Decimal,
        minutesAgo: Int,
        now: Date,
        peakTime: Decimal? = nil,
        actionDuration: Decimal? = nil
    ) -> ComputedPumpHistoryEvent {
        ComputedPumpHistoryEvent.forTest(
            type: .bolus,
            timestamp: now - minutesAgo.minutesToSeconds,
            insulin: insulin,
            peakTime: peakTime,
            actionDuration: actionDuration
        )
    }

    func expectIdentical(_ lhs: IobTotal, _ rhs: IobTotal, _ comment: Comment) {
        #expect(lhs.iob == rhs.iob, comment)
        #expect(lhs.activity == rhs.activity, comment)
        #expect(lhs.basaliob == rhs.basaliob, comment)
        #expect(lhs.bolusiob == rhs.bolusiob, comment)
        #expect(lhs.netbasalinsulin == rhs.netbasalinsulin, comment)
        #expect(lhs.bolusinsulin == rhs.bolusinsulin, comment)
    }

    /// The invariant the whole change rests on: a snapshot equal to the profile's model
    /// must not move a single digit against no snapshot at all.
    @Test(
        "should produce identical results for nil and profile-equal snapshots",
        arguments: [
            (InsulinCurve.rapidActing, false, Decimal(0), Decimal(75), Decimal(6)),
            (InsulinCurve.ultraRapid, false, Decimal(0), Decimal(55), Decimal(6)),
            (InsulinCurve.rapidActing, true, Decimal(100), Decimal(100), Decimal(6)),
            (InsulinCurve.ultraRapid, true, Decimal(40), Decimal(40), Decimal(5.5))
        ]
    ) func identicalForProfileEqualSnapshots(
        curve: InsulinCurve,
        useCustomPeakTime: Bool,
        insulinPeakTime: Decimal,
        peakTime: Decimal,
        dia: Decimal
    ) async throws {
        let now = Date()
        let profile = createProfile(
            dia: dia,
            curve: curve,
            useCustomPeakTime: useCustomPeakTime,
            insulinPeakTime: insulinPeakTime
        )
        let doses: [(insulin: Decimal, minutesAgo: Int)] = [
            (0.05, 350), (2.3, 310), (-0.05, 240), (0.05, 180),
            (1.15, 95), (-0.05, 60), (7.25, 33), (0.05, 2)
        ]
        let withoutSnapshot = doses.map { createTreatment(insulin: $0.insulin, minutesAgo: $0.minutesAgo, now: now) }
        let withSnapshot = doses.map {
            createTreatment(
                insulin: $0.insulin,
                minutesAgo: $0.minutesAgo,
                now: now,
                peakTime: peakTime,
                actionDuration: dia
            )
        }

        let prepared = try IobCalculation.prepare(treatments: withoutSnapshot, profile: profile)
        let preparedWithSnapshot = try IobCalculation.prepare(treatments: withSnapshot, profile: profile)

        for minutes in stride(from: 0, to: 240, by: 5) {
            let time = now + minutes.minutesToSeconds
            expectIdentical(
                try IobCalculation.iobTotal(prepared: prepared, profile: profile, time: time),
                try IobCalculation.iobTotal(prepared: preparedWithSnapshot, profile: profile, time: time),
                "snapshot equal to the profile must not change the result at +\(minutes)m"
            )
        }
    }

    /// A stored peak outside `0 < peak < end/2` or a non-positive duration would make the
    /// exponential constants undefined, which `contributions` swallows as a silent zero.
    @Test(
        "should fall back to the profile model for an unusable snapshot",
        arguments: [
            (Decimal?(0), Decimal?.none),
            (Decimal?(-75), Decimal?.none),
            (Decimal?(180), Decimal?.none), // exactly end/2 for the profile's 6 h
            (Decimal?(200), Decimal?.none),
            (Decimal?.none, Decimal?(0)),
            (Decimal?.none, Decimal?(-6)),
            (Decimal?(0), Decimal?(0))
        ]
    ) func unusableSnapshotFallsBackToProfile(peakTime: Decimal?, actionDuration: Decimal?) async throws {
        let now = Date()
        let profile = createProfile(dia: 6, curve: .rapidActing)
        let doses: [(insulin: Decimal, minutesAgo: Int)] = [(-0.05, 200), (0.05, 120), (7.0, 30)]
        let withoutSnapshot = doses.map { createTreatment(insulin: $0.insulin, minutesAgo: $0.minutesAgo, now: now) }
        let withSnapshot = doses.map {
            createTreatment(
                insulin: $0.insulin,
                minutesAgo: $0.minutesAgo,
                now: now,
                peakTime: peakTime,
                actionDuration: actionDuration
            )
        }

        let prepared = try IobCalculation.prepare(treatments: withSnapshot, profile: profile)
        for minutes in stride(from: 0, to: 240, by: 15) {
            let time = now + minutes.minutesToSeconds
            expectIdentical(
                try IobCalculation.iobTotal(treatments: withoutSnapshot, profile: profile, time: time),
                try IobCalculation.iobTotal(prepared: prepared, profile: profile, time: time),
                "an unusable snapshot must give the profile's result at +\(minutes)m"
            )
        }
        #expect(try IobCalculation.iobTotal(prepared: prepared, profile: profile, time: now).iob > 0)
    }

    /// Every user's database on the first loop after this ships: rows written before the
    /// upgrade carry no snapshot, rows written after it carry the same model.
    @Test("should treat a partly snapshotted history like an unsnapshotted one") func mixedUpgradeState() async throws {
        let now = Date()
        let profile = createProfile(dia: 6, curve: .ultraRapid)
        let doses: [(insulin: Decimal, minutesAgo: Int)] = [
            (0.05, 330), (3.4, 280), (-0.05, 210), (0.05, 150), (2.1, 70), (0.05, 5)
        ]
        let withoutSnapshot = doses.map { createTreatment(insulin: $0.insulin, minutesAgo: $0.minutesAgo, now: now) }
        // older half pre-upgrade, newer half snapshotted with the profile's own model
        let mixed = doses.enumerated().map { index, dose in
            createTreatment(
                insulin: dose.insulin,
                minutesAgo: dose.minutesAgo,
                now: now,
                peakTime: index < 3 ? nil : 55,
                actionDuration: index < 3 ? nil : 6
            )
        }

        for minutes in stride(from: 0, to: 240, by: 15) {
            let time = now + minutes.minutesToSeconds
            expectIdentical(
                try IobCalculation.iobTotal(treatments: withoutSnapshot, profile: profile, time: time),
                try IobCalculation.iobTotal(treatments: mixed, profile: profile, time: time),
                "mixed snapshots equal to the profile must not change the result at +\(minutes)m"
            )
        }
    }

    /// The Core Data row carries the snapshot into `PumpHistoryEvent`, this hop carries it on
    /// into the IOB calculation; dropping it here would silently revert to profile-only.
    @Test("should carry the insulin model into the computed event") func computedEventCarriesSnapshot() async throws {
        let event = PumpHistoryEvent(
            id: "1",
            type: .bolus,
            timestamp: Date(),
            amount: 2.5,
            insulinType: "lyumjev",
            peakTime: 55,
            actionDuration: 6
        )

        let computed = event.computedEvent()

        #expect(computed.insulinType == "lyumjev")
        #expect(computed.peakTime == 55)
        #expect(computed.actionDuration == 6)
    }

    /// Expected values computed from the oref exponential formulas outside of Trio:
    /// 0.8 U at 370m (peak 75, 7h) -> 0.003168, 1.5 U at 310m (peak 55, 5h) -> 0 (past its own DIA),
    /// 2.0 U at 60m (profile: peak 75, 6h) -> 1.558592, 1.0 U at 30m (peak 55, 5h) -> 0.884317
    @Test("should curve each dose with its own insulin model") func mixedInsulinModels() async throws {
        let now = Date()
        let profile = createProfile(dia: 6, curve: .rapidActing)
        let treatments = [
            createTreatment(insulin: 0.8, minutesAgo: 370, now: now, peakTime: 75, actionDuration: 7),
            createTreatment(insulin: 1.5, minutesAgo: 310, now: now, peakTime: 55, actionDuration: 5),
            createTreatment(insulin: 2.0, minutesAgo: 60, now: now),
            createTreatment(insulin: 1.0, minutesAgo: 30, now: now, peakTime: 55, actionDuration: 5)
        ]

        let result = try IobCalculation.iobTotal(treatments: treatments, profile: profile, time: now)

        #expect(result.iob == 2.446)
        #expect(result.activity == 0.0177)
        #expect(result.bolusiob == 2.446)
        // the 1.5 U dose is past its own 5 h duration, so it adds neither IOB nor insulin
        #expect(result.bolusinsulin == 3.8)

        // the same history under one profile-wide model: the 0.8 U dose falls outside the
        // profile's 6 h window and the two 5 h doses decay more slowly
        let profileOnly = treatments.map {
            createTreatment(
                insulin: $0.insulin ?? 0,
                minutesAgo: Int(now.timeIntervalSince($0.timestamp) / 60),
                now: now
            )
        }
        let profileResult = try IobCalculation.iobTotal(treatments: profileOnly, profile: profile, time: now)
        #expect(profileResult.iob == 2.502)
    }

    /// 2 U/h over a 1 U/h schedule from 00:30 to 02:00, with a suspend from 01:10 to 01:20:
    /// the temp basal is cut at 30-minute marks, at the 01:00 profile break and around the
    /// suspend. Every slice must still deliver the insulin model the temp basal was given.
    @Test("should give temp basal micro-boluses the temp basal's insulin model") func tempBolusesInheritModel() async throws {
        let now = Calendar.current.startOfDay(for: Date()) + 2.hoursToSeconds
        let tempBasalStart = now - 90.minutesToSeconds

        let pumpHistory = [
            ComputedPumpHistoryEvent.forTest(
                type: .tempBasal,
                timestamp: tempBasalStart,
                rate: 2,
                temp: .absolute,
                peakTime: 55,
                actionDuration: 5
            ),
            ComputedPumpHistoryEvent.forTest(
                type: .tempBasalDuration,
                timestamp: tempBasalStart,
                durationMin: 90
            ),
            ComputedPumpHistoryEvent.forTest(type: .pumpSuspend, timestamp: now - 50.minutesToSeconds),
            ComputedPumpHistoryEvent.forTest(type: .pumpResume, timestamp: now - 40.minutesToSeconds),
            ComputedPumpHistoryEvent.forTest(type: .bolus, timestamp: now - 10.minutesToSeconds, amount: 1.5)
        ]

        var profile = createProfile(dia: 6, curve: .rapidActing)
        profile.currentBasal = 1
        profile.maxDailyBasal = 1
        profile.basalprofile = [
            BasalProfileEntry(start: "00:00:00", minutes: 0, rate: 1),
            BasalProfileEntry(start: "01:00:00", minutes: 60, rate: 1)
        ]
        profile.suspendZerosIob = true

        let treatments = try IobHistory.calcTempTreatments(
            history: pumpHistory,
            profile: profile,
            clock: now,
            autosens: nil,
            zeroTempDuration: nil
        )

        let tempBoluses = treatments.filter(\.isTempBolus)
        let fromTempBasal = tempBoluses.filter { ($0.insulin ?? 0) > 0 }
        let fromSuspend = tempBoluses.filter { ($0.insulin ?? 0) < 0 }

        #expect(!fromTempBasal.isEmpty)
        #expect(fromTempBasal.allSatisfy { $0.peakTime == 55 && $0.actionDuration == 5 })
        // the zero temps injected for a suspend have no insulin model and fall back to the profile
        #expect(!fromSuspend.isEmpty)
        #expect(fromSuspend.allSatisfy { $0.peakTime == nil && $0.actionDuration == nil })
        // the bolus carries no snapshot of its own
        #expect(treatments.contains { $0.insulin == 1.5 && $0.peakTime == nil })

        // the faster model on the temp basal leaves less of it active than the profile's model
        let profileModelTreatments = treatments.map {
            ComputedPumpHistoryEvent.forTest(
                type: $0.type,
                timestamp: $0.timestamp,
                amount: $0.amount,
                duration: $0.duration,
                rate: $0.rate,
                insulin: $0.insulin
            )
        }
        let mixed = try IobCalculation.iobTotal(treatments: treatments, profile: profile, time: now)
        let profileOnly = try IobCalculation.iobTotal(treatments: profileModelTreatments, profile: profile, time: now)
        #expect(mixed.basaliob < profileOnly.basaliob)
        #expect(mixed.bolusiob == profileOnly.bolusiob)
    }
}
