import Foundation
import Testing
@testable import Trio

/// Inhaled Technosphere insulin. Expected values were computed outside Trio from the
/// anchors in the model specification (peak 33.4 / 42.6 / 55.0 min and end 109.0 / 186.7 /
/// 384.6 min at 4 / 12 / 48 labelled units, linear in ln D, potency 0.5).
@Suite("Afrezza Insulin Model Tests") struct AfrezzaModelTests {
    let afrezza = IobCalculation.Afrezza.identifier

    func createProfile(dia: Decimal = 6, curve: InsulinCurve = .rapidActing) -> Profile {
        var profile = Profile()
        profile.curve = curve
        profile.useCustomPeakTime = false
        profile.insulinPeakTime = 0
        profile.dia = dia
        return profile
    }

    func createDose(
        _ amount: Decimal,
        minutesAgo: Int,
        now: Date,
        insulinType: String?,
        peakTime: Decimal? = nil,
        actionDuration: Decimal? = nil
    ) -> ComputedPumpHistoryEvent {
        ComputedPumpHistoryEvent.forTest(
            type: .bolus,
            timestamp: now - minutesAgo.minutesToSeconds,
            amount: amount,
            insulinType: insulinType,
            peakTime: peakTime,
            actionDuration: actionDuration
        )
    }

    /// The production path: `calcTempTreatments` is where `amount` becomes the `insulin` the
    /// algorithm counts, so every vector below also exercises the potency conversion.
    func iobTotal(_ history: [ComputedPumpHistoryEvent], profile: Profile, at time: Date) throws -> IobTotal {
        let treatments = try IobHistory.calcTempTreatments(
            history: history,
            profile: profile,
            clock: time,
            autosens: nil,
            zeroTempDuration: nil
        )
        return try IobCalculation.iobTotal(treatments: treatments, profile: profile, time: time)
    }

    @Test(
        "should resolve peak and end from the labelled dose",
        arguments: [
            (Decimal(4), 33.4, 109.0),
            (Decimal(12), 42.6, 186.7),
            (Decimal(48), 55.0, 384.6)
        ]
    ) func timingMatchesTheClampAnchors(dose: Decimal, peak: Double, end: Double) async throws {
        let timing = IobCalculation.Afrezza.timing(labelledDose: dose)

        #expect(timing.peak == peak)
        #expect(timing.end == end)
    }

    /// Peak and end both rise with the dose, so the curve moves monotonically between anchors
    @Test("should move the curve monotonically with the dose") func timingIsMonotoneInDose() async throws {
        var previous = IobCalculation.Afrezza.timing(labelledDose: 4)
        for step in 1 ... 880 {
            let dose = Decimal(4) + Decimal(step) / 20
            let timing = IobCalculation.Afrezza.timing(labelledDose: dose)
            #expect(timing.peak >= previous.peak, "peak fell at \(dose) U")
            #expect(timing.end >= previous.end, "end fell at \(dose) U")
            previous = timing
        }
        #expect(previous.peak == 55.0)
        #expect(previous.end == 384.6)
    }

    /// Nothing below 4 or above 48 labelled units was measured, so both ends hold flat.
    /// Bit-identical constants, not merely close ones.
    @Test(
        "should hold the curve flat outside the measured dose range",
        arguments: [(Decimal(2), Decimal(4)), (Decimal(0.5), Decimal(4)), (Decimal(60), Decimal(48)), (Decimal(100), Decimal(48))]
    ) func curveHeldFlatOutsideRange(dose: Decimal, anchor: Decimal) async throws {
        let held = IobCalculation.Afrezza.curveConstants(labelledDose: dose)
        let anchored = IobCalculation.Afrezza.curveConstants(labelledDose: anchor)

        #expect(held.end == anchored.end)
        #expect(held.tau == anchored.tau)
        #expect(held.c0 == anchored.c0)
        #expect(held.c1 == anchored.c1)
        #expect(held.c2 == anchored.c2)
    }

    struct DoseVector {
        let dose: Decimal
        let minutesAgo: Int
        let iob: Decimal
        let activity: Decimal
    }

    /// Section E of the model specification, recomputed independently. IOB is `iobFrac * 0.5 * D`.
    static let doseVectors: [DoseVector] = [
        DoseVector(dose: 4, minutesAgo: 0, iob: 2.0, activity: 0.0),
        DoseVector(dose: 4, minutesAgo: 12, iob: 1.865, activity: 0.0202),
        DoseVector(dose: 4, minutesAgo: 30, iob: 1.381, activity: 0.0305),
        DoseVector(dose: 4, minutesAgo: 33, iob: 1.289, activity: 0.0307),
        DoseVector(dose: 4, minutesAgo: 60, iob: 0.538, activity: 0.0229),
        DoseVector(dose: 4, minutesAgo: 90, iob: 0.074, activity: 0.0081),
        DoseVector(dose: 4, minutesAgo: 109, iob: 0.0, activity: 0.0),
        DoseVector(dose: 12, minutesAgo: 0, iob: 6.0, activity: 0.0),
        DoseVector(dose: 12, minutesAgo: 12, iob: 5.768, activity: 0.0353),
        DoseVector(dose: 12, minutesAgo: 30, iob: 4.878, activity: 0.0589),
        DoseVector(dose: 12, minutesAgo: 43, iob: 4.082, activity: 0.0624),
        DoseVector(dose: 12, minutesAgo: 60, iob: 3.048, activity: 0.058),
        DoseVector(dose: 12, minutesAgo: 90, iob: 1.559, activity: 0.0404),
        DoseVector(dose: 12, minutesAgo: 120, iob: 0.623, activity: 0.0226),
        DoseVector(dose: 12, minutesAgo: 180, iob: 0.004, activity: 0.0013),
        DoseVector(dose: 12, minutesAgo: 187, iob: 0.0, activity: 0.0),
        DoseVector(dose: 48, minutesAgo: 0, iob: 24.0, activity: 0.0),
        DoseVector(dose: 48, minutesAgo: 12, iob: 23.479, activity: 0.0808),
        DoseVector(dose: 48, minutesAgo: 30, iob: 21.352, activity: 0.1464),
        DoseVector(dose: 48, minutesAgo: 55, iob: 17.272, activity: 0.1708),
        DoseVector(dose: 48, minutesAgo: 60, iob: 16.419, activity: 0.1701),
        DoseVector(dose: 48, minutesAgo: 90, iob: 11.602, activity: 0.147),
        DoseVector(dose: 48, minutesAgo: 120, iob: 7.714, activity: 0.1118),
        DoseVector(dose: 48, minutesAgo: 180, iob: 2.928, activity: 0.0522),
        DoseVector(dose: 48, minutesAgo: 240, iob: 0.887, activity: 0.0198),
        DoseVector(dose: 48, minutesAgo: 300, iob: 0.181, activity: 0.0058),
        DoseVector(dose: 48, minutesAgo: 385, iob: 0.0, activity: 0.0)
    ]

    @Test(
        "should produce the specified IOB and activity per labelled dose",
        arguments: AfrezzaModelTests.doseVectors
    ) func doseVectorsMatchTheSpecification(vector: DoseVector) async throws {
        let now = Date()
        let profile = createProfile()
        let history = [createDose(vector.dose, minutesAgo: vector.minutesAgo, now: now, insulinType: afrezza)]

        let result = try iobTotal(history, profile: profile, at: now)

        #expect(result.iob == vector.iob)
        #expect(result.activity == vector.activity)
        #expect(result.bolusiob == vector.iob, "an Afrezza dose is a bolus, not a basal micro-bolus")
    }

    /// IOB must fall from the full subcutaneous-equivalent dose to zero without ever rising
    @Test(
        "should decay monotonically from the full dose to zero",
        arguments: [
            Decimal(2),
            Decimal(4),
            Decimal(string: "4.5077")!,
            Decimal(8),
            Decimal(12),
            Decimal(16),
            Decimal(24),
            Decimal(48),
            Decimal(60)
        ]
    ) func iobIsMonotoneAndBounded(dose: Decimal) async throws {
        let now = Date()
        let profile = createProfile()
        let end = Int(IobCalculation.Afrezza.timing(labelledDose: dose).end) + 2
        let full = dose * IobCalculation.Afrezza.potency
        var previous = Decimal.greatestFiniteMagnitude

        for minutes in 0 ... end {
            let history = [createDose(dose, minutesAgo: minutes, now: now, insulinType: afrezza)]
            let iob = try iobTotal(history, profile: profile, at: now).iob
            #expect(iob <= previous, "IOB rose at \(minutes) min for \(dose) U")
            #expect(iob >= 0, "IOB went negative at \(minutes) min for \(dose) U")
            #expect(iob <= full + 0.0005, "IOB exceeded the dose at \(minutes) min for \(dose) U")
            previous = iob
        }
        #expect(previous == 0)
    }

    /// Activity is the derivative of IOB, so summed over the duration it must return the dose.
    /// Catches an activity curve that does not belong to the IOB curve it ships with.
    @Test(
        "should integrate activity back to the dose",
        arguments: [Decimal(4), Decimal(12), Decimal(48)]
    ) func activityIntegratesToTheDose(dose: Decimal) async throws {
        let now = Date()
        let profile = createProfile()
        let end = Int(IobCalculation.Afrezza.timing(labelledDose: dose).end) + 1
        var delivered = Decimal(0)

        for minutes in 0 ... end {
            let history = [createDose(dose, minutesAgo: minutes, now: now, insulinType: afrezza)]
            delivered += try iobTotal(history, profile: profile, at: now).activity
        }

        let expected = dose * IobCalculation.Afrezza.potency
        #expect(abs(delivered - expected) / expected < 0.01, "integrated \(delivered) U against \(expected) U")
    }

    /// The activity maximum has to sit at the clamp's time to peak glucose infusion rate
    @Test(
        "should peak its activity at the dose's peak time",
        arguments: [Decimal(4), Decimal(12), Decimal(48)]
    ) func activityPeaksAtTheResolvedPeak(dose: Decimal) async throws {
        let now = Date()
        let profile = createProfile()
        let timing = IobCalculation.Afrezza.timing(labelledDose: dose)
        var activities: [Decimal] = []

        for minutes in 0 ... Int(timing.end) {
            let history = [createDose(dose, minutesAgo: minutes, now: now, insulinType: afrezza)]
            activities.append(try iobTotal(history, profile: profile, at: now).activity)
        }

        // reported activity is rounded to 4 decimals, so the top of the curve is a short
        // plateau; the resolved peak minute has to be on it
        #expect(activities[Int(timing.peak.rounded())] == activities.max())
    }

    /// `end / peak` sweeps through 2 + sqrt(2) near D = 4.5077, where `c2` is exactly zero for
    /// two adjacent doubles and the shipped IOB expression evaluates `0 * inf`. The `isFinite`
    /// guard would turn that into zero IOB, i.e. silently more insulin.
    @Test(
        "should stay finite and non-zero across the kernel's removable singularity",
        arguments: ["4.5077", "4.507699468849413", "4.507699468849414", "4.507699468849415", "4.50770001"]
    ) func singularityDoseKeepsItsIob(dose: String) async throws {
        let now = Date()
        let profile = createProfile()
        let amount = try #require(Decimal(string: dose))

        #expect(IobCalculation.Afrezza.curveConstants(labelledDose: amount).c2 != 0)

        let history = [createDose(amount, minutesAgo: 30, now: now, insulinType: afrezza)]
        let result = try iobTotal(history, profile: profile, at: now)

        #expect(result.iob == 1.602)
        #expect(result.activity == 0.0324)
    }

    /// oref superposes doses linearly. 8 U at t=0 plus 8 U at t=60, read at t=90.
    @Test("should superpose two doses linearly") func superposesTwoDoses() async throws {
        let now = Date()
        let profile = createProfile()
        let history = [
            createDose(8, minutesAgo: 90, now: now, insulinType: afrezza),
            createDose(8, minutesAgo: 30, now: now, insulinType: afrezza)
        ]

        let result = try iobTotal(history, profile: profile, at: now)

        #expect(result.iob == 3.867)
        #expect(result.activity == 0.071)
        #expect(result.bolusinsulin == 8.0)
    }

    /// A 48 U dose runs 384.6 minutes. The IOB window has to follow the dose, not the profile.
    @Test("should outlive a profile DIA shorter than the dose's own duration") func outlivesAShortProfileDia() async throws {
        let now = Date()
        let profile = createProfile(dia: 5)
        let history = [createDose(48, minutesAgo: 300, now: now, insulinType: afrezza)]

        let result = try iobTotal(history, profile: profile, at: now)

        #expect(result.iob == 0.181)
        #expect(result.activity == 0.0058)
    }

    /// Storage snapshots a subcutaneous model onto every typed dose. For Afrezza that snapshot
    /// is meaningless and the dose-dependent curve must win, along with the 5 h floor it skips.
    @Test("should ignore a stored peak and action duration") func ignoresTheStoredSnapshot() async throws {
        let now = Date()
        let profile = createProfile(dia: 6)
        let plain = [createDose(12, minutesAgo: 60, now: now, insulinType: afrezza)]
        let snapshotted = [createDose(
            12,
            minutesAgo: 60,
            now: now,
            insulinType: afrezza,
            peakTime: 75,
            actionDuration: 6
        )]

        let expected = try iobTotal(plain, profile: profile, at: now)
        let actual = try iobTotal(snapshotted, profile: profile, at: now)

        #expect(actual.iob == expected.iob)
        #expect(actual.activity == expected.activity)
        #expect(actual.iob == 3.048)
    }

    /// Potency applies to the amount the algorithm counts, not to the amount that is stored
    @Test("should count half of a labelled Afrezza unit") func countsHalfOfALabelledUnit() async throws {
        let now = Date()
        let profile = createProfile()
        let inhaled = [createDose(12, minutesAgo: 0, now: now, insulinType: afrezza)]
        let subcutaneous = [createDose(12, minutesAgo: 0, now: now, insulinType: "lyumjev")]

        #expect(try iobTotal(inhaled, profile: profile, at: now).bolusinsulin == 6)
        #expect(try iobTotal(subcutaneous, profile: profile, at: now).bolusinsulin == 12)
        #expect(inhaled[0].amount == 12, "storage keeps the labelled dose")
    }

    /// Nothing may change for a history without an Afrezza dose, whatever else it carries
    @Test(
        "should not change a history that has no Afrezza dose",
        arguments: [nil, "lyumjev", "novolog", "fiasp"]
    ) func untouchedWithoutAfrezza(insulinType: String?) async throws {
        let now = Date()
        let profile = createProfile(dia: 6)
        let doses: [(amount: Decimal, minutesAgo: Int)] = [(0.05, 300), (3.4, 200), (-0.05, 120), (1.15, 45), (0.05, 5)]
        let typed = doses.map { createDose($0.amount, minutesAgo: $0.minutesAgo, now: now, insulinType: insulinType) }
        let untyped = doses.map { createDose($0.amount, minutesAgo: $0.minutesAgo, now: now, insulinType: nil) }

        for minutes in stride(from: 0, to: 240, by: 15) {
            let time = now + minutes.minutesToSeconds
            let expected = try iobTotal(untyped, profile: profile, at: time)
            let actual = try iobTotal(typed, profile: profile, at: time)
            #expect(actual.iob == expected.iob, "iob moved at +\(minutes)m")
            #expect(actual.activity == expected.activity, "activity moved at +\(minutes)m")
            #expect(actual.basaliob == expected.basaliob)
            #expect(actual.bolusiob == expected.bolusiob)
            #expect(actual.netbasalinsulin == expected.netbasalinsulin)
            #expect(actual.bolusinsulin == expected.bolusinsulin)
        }
        #expect(try iobTotal(typed, profile: profile, at: now).iob > 0)
    }

    /// A realistic mixture: a pump bolus on the profile model, a temp basal above schedule
    /// (which becomes 0.05 U micro-boluses on the profile model) and one inhaled dose.
    /// Hand-checked bolus accumulators at `now`, in timestamp order:
    /// 12 U Afrezza at 90 min -> 1.559302, plus 3 U at 45 min (peak 75, 6 h) -> 2.579344.
    @Test("should mix pump doses, temp basal micro-boluses and an Afrezza dose") func mixedHistory() async throws {
        let now = Calendar.current.startOfDay(for: Date()) + 3.hoursToSeconds
        var profile = createProfile(dia: 6)
        profile.currentBasal = 1
        profile.maxDailyBasal = 1
        profile.basalprofile = [BasalProfileEntry(start: "00:00:00", minutes: 0, rate: 1)]

        let pumpOnly = [
            ComputedPumpHistoryEvent.forTest(
                type: .tempBasal,
                timestamp: now - 60.minutesToSeconds,
                rate: 2,
                temp: .absolute
            ),
            ComputedPumpHistoryEvent.forTest(type: .tempBasalDuration, timestamp: now - 60.minutesToSeconds, durationMin: 60),
            ComputedPumpHistoryEvent.forTest(type: .bolus, timestamp: now - 45.minutesToSeconds, amount: 3)
        ]
        let mixed = pumpOnly + [createDose(12, minutesAgo: 90, now: now, insulinType: afrezza)]

        let result = try iobTotal(mixed.sorted { $0.timestamp < $1.timestamp }, profile: profile, at: now)
        let withoutAfrezza = try iobTotal(pumpOnly, profile: profile, at: now)

        #expect(result.bolusiob == 4.139)
        #expect(result.bolusinsulin == 9.0, "3 U from the pump plus 0.5 * 12 labelled Afrezza units")
        // the inhaled dose is a bolus and must not reach the basal accumulators
        #expect(result.basaliob == withoutAfrezza.basaliob)
        #expect(result.netbasalinsulin == withoutAfrezza.netbasalinsulin)
        #expect(withoutAfrezza.basaliob > 0)
        #expect(result.iob > withoutAfrezza.iob)
    }
}
