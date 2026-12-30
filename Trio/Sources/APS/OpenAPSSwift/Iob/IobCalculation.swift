import Foundation

struct IobTotal: Codable {
    let iob: Decimal
    let activity: Decimal
    let basaliob: Decimal
    let bolusiob: Decimal
    let netbasalinsulin: Decimal
    let bolusinsulin: Decimal
    let time: Date
}

enum IobCalculation {
    struct IobCalculationResult {
        let activityContrib: Double
        let iobContrib: Double
    }

    /// Effective insulinPeakTime in minutes, taking into account `useCustomPeakTime`.
    /// Bilinear has no exponential peak and yields nil.
    /// - Note: defaults mirror LoopKit's `ExponentialInsulinModelPreset` (rapidActingAdult,
    /// fiasp) and custom bounds come from oref0. Literals because the algorithm package
    /// compiles this file without LoopKit; `testDefaultPeaksMatchLoopKit` pins them.
    static func lookupPeak(curve: InsulinCurve, useCustomPeakTime: Bool, insulinPeakTime: Decimal) -> Double? {
        let defaultPeak: Double
        let customBounds: ClosedRange<Double>
        switch curve {
        case .rapidActing:
            defaultPeak = 75
            customBounds = 50 ... 120
        case .ultraRapid:
            defaultPeak = 55
            customBounds = 35 ... 100
        case .bilinear:
            return nil
        }
        guard useCustomPeakTime else { return defaultPeak }
        return Double(insulinPeakTime).clamp(lowerBound: customBounds.lowerBound, upperBound: customBounds.upperBound)
    }

    /// Runs through the IoB calculation for a treatment.
    ///
    /// **IMPORTANT** this calculation uses Doubles internally for performance
    static func iobCalc(
        treatment: ComputedPumpHistoryEvent,
        time: Date,
        dia: Decimal,
        profile: Profile
    ) throws -> IobCalculationResult? {
        guard let insulin = treatment.insulin.map({ Double($0) }) else {
            return nil
        }

        let bolusTime = treatment.timestamp
        let minsAgo = (time.timeIntervalSince(bolusTime) / 60.0).rounded()
        guard let peak = lookupPeak(
            curve: profile.curve,
            useCustomPeakTime: profile.useCustomPeakTime,
            insulinPeakTime: profile.insulinPeakTime
        ) else {
            throw IobError.bilinearCurveNotSupported
        }
        let end = Double(dia) * 60

        guard minsAgo < end else {
            return IobCalculationResult(activityContrib: 0, iobContrib: 0)
        }

        // Calculate the constants exactly as in JavaScript
        let tau = peak * (1 - peak / end) / (1 - 2 * peak / end)
        let a = 2 * tau / end
        let S = 1 / (1 - a + (1 + a) * exp(-end / tau))

        let activityContrib = insulin * (S / pow(tau, 2)) * minsAgo * (1 - minsAgo / end) * exp(-minsAgo / tau)
        let iobContrib = insulin *
            (1 - S * (1 - a) * ((pow(minsAgo, 2) / (tau * end * (1 - a)) - minsAgo / tau - 1) * exp(-minsAgo / tau) + 1))

        guard activityContrib.isFinite, iobContrib.isFinite else {
            return IobCalculationResult(activityContrib: 0, iobContrib: 0)
        }

        return IobCalculationResult(activityContrib: activityContrib, iobContrib: iobContrib)
    }

    /// Round a Double using the same logic as Decimal.jsRounded(scale:):
    /// floor(value * 10^scale + 0.5) / 10^scale
    private static func jsRound(_ value: Double, scale: Int) -> Decimal {
        guard value.isFinite else { return 0 }
        let multiplier = pow(10.0, Double(scale))
        return Decimal((value * multiplier + 0.5).rounded(.down) / multiplier)
    }

    /// Exponential-curve constants; invariant across treatments and time points for a fixed profile.
    /// c0/c1/c2 store the identical left-associated subexpressions of `iobCalc`, so
    /// substituting them yields bit-identical IEEE-754 results.
    struct CurveConstants {
        let end: Double
        let tau: Double
        let c0: Double // S / pow(tau, 2)
        let c1: Double // S * (1 - a)
        let c2: Double // tau * end * (1 - a)
    }

    /// Only valid for exponential curves; `lookupPeak` only returns nil for bilinear
    static func curveConstants(peak: Double, dia: Decimal) -> CurveConstants {
        curveConstants(peak: peak, end: Double(dia) * 60)
    }

    /// `end` in minutes, for a model whose duration is not a whole number of hours
    static func curveConstants(peak: Double, end: Double) -> CurveConstants {
        let tau = peak * (1 - peak / end) / (1 - 2 * peak / end)
        let a = 2 * tau / end
        let S = 1 / (1 - a + (1 + a) * exp(-end / tau))
        return CurveConstants(end: end, tau: tau, c0: S / pow(tau, 2), c1: S * (1 - a), c2: tau * end * (1 - a))
    }

    /// Inhaled Technosphere insulin (Afrezza). Both its time-action curve and the amount the
    /// algorithm counts depend on the labelled dose, so neither comes from the profile.
    /// DRAFT: the anchors and `potency` need clinical review before any in-vivo use.
    enum Afrezza {
        /// `InsulinType.identifier` for Afrezza. A literal because the algorithm package
        /// compiles without LoopKit; it still needs an app-target pin, next to
        /// `testDefaultPeaksMatchLoopKit`.
        static let identifier = "afrezza"

        /// Subcutaneous-equivalent units per labelled Afrezza unit
        static let potency: Decimal = 0.5

        /// tGIRmax and tGIRend in minutes at 4, 12 and 48 labelled units, T1D euglycemic clamp
        private static let anchors: [(lnDose: Double, peak: Double, end: Double)] = [
            (log(4), 33.4, 109.0),
            (log(12), 42.6, 186.7),
            (log(48), 55.0, 384.6)
        ]

        /// Peak and end, linear in `ln D` between the anchors and held flat outside them:
        /// nothing below 4 or above 48 labelled units was measured
        static func timing(labelledDose dose: Decimal) -> (peak: Double, end: Double) {
            let x = log(Double(dose))
            guard x > anchors[0].lnDose else { return (anchors[0].peak, anchors[0].end) }
            guard x < anchors[2].lnDose else { return (anchors[2].peak, anchors[2].end) }
            let (lo, hi) = x <= anchors[1].lnDose ? (anchors[0], anchors[1]) : (anchors[1], anchors[2])
            let f = (x - lo.lnDose) / (hi.lnDose - lo.lnDose)
            return (lo.peak + (hi.peak - lo.peak) * f, lo.end + (hi.end - lo.end) * f)
        }

        static func curveConstants(labelledDose dose: Decimal) -> CurveConstants {
            let (peak, end) = timing(labelledDose: dose)
            let constants = IobCalculation.curveConstants(peak: peak, end: end)
            // c2 is exactly 0 where end/peak hits 2 + sqrt(2), two doubles wide around
            // D = 4.5077; there the IOB expression is 0 * inf and the dose reads as zero IOB
            guard constants.c2 == 0 else { return constants }
            return IobCalculation.curveConstants(peak: peak.nextUp, end: end)
        }
    }

    /// The amount the algorithm counts for a dose. Labelled Afrezza units are not subcutaneous
    /// units; `amount` keeps the labelled dose so the curve resolver still sees it.
    static func subcutaneousEquivalent(of event: ComputedPumpHistoryEvent) -> Decimal? {
        guard let amount = event.amount else { return nil }
        return event.insulinModel?.typeIdentifier == Afrezza.identifier ? amount * Afrezza.potency : amount
    }

    /// Same math as `iobCalc` with the loop-invariant constants substituted
    private static func contributions(insulin: Double, minsAgo: Double, constants: CurveConstants) -> IobCalculationResult {
        guard minsAgo < constants.end else {
            return IobCalculationResult(activityContrib: 0, iobContrib: 0)
        }

        let decay = exp(-minsAgo / constants.tau)
        let activityContrib = insulin * constants.c0 * minsAgo * (1 - minsAgo / constants.end) * decay
        let iobContrib = insulin *
            (1 - constants.c1 * ((pow(minsAgo, 2) / constants.c2 - minsAgo / constants.tau - 1) * decay + 1))

        guard activityContrib.isFinite, iobContrib.isFinite else {
            return IobCalculationResult(activityContrib: 0, iobContrib: 0)
        }

        return IobCalculationResult(activityContrib: activityContrib, iobContrib: iobContrib)
    }

    fileprivate typealias PreparedEntry = (timestamp: Date, insulin: Double, constants: CurveConstants)

    /// The insulin model of one dose: its own snapshot where it has one, the profile elsewhere
    private struct CurveKey: Hashable {
        let peak: Double
        let dia: Decimal
    }

    /// Treatments preprocessed once for repeated `iobTotal` calls at different time points.
    /// Entries keep the original (sorted) order; nil-insulin events are dropped because
    /// they never contribute to any accumulator.
    struct PreparedIobInputs {
        fileprivate let entries: [PreparedEntry]
        fileprivate let treatments: [ComputedPumpHistoryEvent]
        fileprivate let dia: Decimal
        /// widest DIA over the entries; each entry's own `end` still bounds its contribution
        fileprivate let diaSeconds: Double
        fileprivate let isBilinear: Bool
    }

    /// `treatments` must be sorted ascending by timestamp (calcTempTreatments output is)
    static func prepare(treatments: [ComputedPumpHistoryEvent], profile: Profile) throws -> PreparedIobInputs {
        guard var dia = profile.dia else {
            throw IobError.diaNotSet
        }
        if dia < 5 {
            dia = 5
        }
        assert(
            zip(treatments, treatments.dropFirst()).allSatisfy { $0.timestamp <= $1.timestamp },
            "iobTotal treatments must be sorted ascending"
        )
        var diaSeconds = Double(dia * 60 * 60)
        guard profile.curve != .bilinear else {
            return PreparedIobInputs(
                entries: [],
                treatments: treatments,
                dia: dia,
                diaSeconds: diaSeconds,
                isBilinear: true
            )
        }
        guard let profilePeak = lookupPeak(
            curve: profile.curve,
            useCustomPeakTime: profile.useCustomPeakTime,
            insulinPeakTime: profile.insulinPeakTime
        ) else {
            throw IobError.bilinearCurveNotSupported
        }

        var cache: [CurveKey: CurveConstants] = [:]
        var entries: [PreparedEntry] = []
        entries.reserveCapacity(treatments.count)
        for event in treatments {
            guard let insulin = event.insulin else { continue }
            // an inhaled dose takes its curve from the labelled dose: neither the profile's
            // model nor the 5 h floor below describes it
            if event.insulinModel?.typeIdentifier == Afrezza.identifier, let dose = event.amount, dose > 0 {
                let constants = Afrezza.curveConstants(labelledDose: dose)
                diaSeconds = max(diaSeconds, constants.end * 60)
                entries.append((timestamp: event.timestamp, insulin: Double(insulin), constants: constants))
                continue
            }
            var eventDia = dia
            if let storedDia = event.insulinModel?.actionDuration {
                if storedDia > 0 {
                    eventDia = storedDia
                } else {
                    warning(.algorithm, "Dose action duration \(storedDia) h invalid, using profile DIA \(dia) h")
                }
            }
            if eventDia < 5 {
                eventDia = 5
            }
            // the exponential constants are only defined for 0 < peak < end/2
            var peak = profilePeak
            if let storedPeak = (event.insulinModel?.peakTime).map({ Double($0) }) {
                if storedPeak > 0, storedPeak < Double(eventDia) * 30 {
                    peak = storedPeak
                } else {
                    warning(
                        .algorithm,
                        "Dose peak \(storedPeak) min invalid for DIA \(eventDia) h, using profile peak \(profilePeak) min"
                    )
                }
            }
            let key = CurveKey(peak: peak, dia: eventDia)
            let constants: CurveConstants
            if let cached = cache[key] {
                constants = cached
            } else {
                constants = curveConstants(peak: key.peak, dia: key.dia)
                cache[key] = constants
                diaSeconds = max(diaSeconds, Double(eventDia * 60 * 60))
            }
            entries.append((timestamp: event.timestamp, insulin: Double(insulin), constants: constants))
        }
        return PreparedIobInputs(
            entries: entries,
            treatments: treatments,
            dia: dia,
            diaSeconds: diaSeconds,
            isBilinear: false
        )
    }

    /// First index whose timestamp makes `predicate` false — entries are sorted, so
    /// this is a binary-searched partition point
    private static func partitionPoint(
        of entries: [PreparedEntry],
        while predicate: (Date) -> Bool
    ) -> Int {
        var low = 0
        var high = entries.count
        while low < high {
            let mid = low + (high - low) / 2
            if predicate(entries[mid].timestamp) {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    static func iobTotal(treatments: [ComputedPumpHistoryEvent], profile: Profile, time now: Date) throws -> IobTotal {
        try iobTotal(prepared: prepare(treatments: treatments, profile: profile), profile: profile, time: now)
    }

    static func iobTotal(prepared: PreparedIobInputs, profile: Profile, time now: Date) throws -> IobTotal {
        // bilinear keeps the per-treatment path so its throw behavior is unchanged
        guard !prepared.isBilinear else {
            return try bilinearIobTotal(treatments: prepared.treatments, profile: profile, dia: prepared.dia, now: now)
        }

        var iob = 0.0
        var basaliob = 0.0
        var bolusiob = 0.0
        var netbasalinsulin = 0.0
        var bolusinsulin = 0.0
        var activity = 0.0

        let diaAgo = now - prepared.diaSeconds
        // window (diaAgo, now] over the sorted entries selects the same elements,
        // in the same order, as the previous full-array filter
        let start = partitionPoint(of: prepared.entries, while: { $0 <= diaAgo })
        let end = partitionPoint(of: prepared.entries, while: { $0 <= now })

        for entry in prepared.entries[start ..< end] {
            let minsAgo = (now.timeIntervalSince(entry.timestamp) / 60.0).rounded()
            let tIOB = contributions(insulin: entry.insulin, minsAgo: minsAgo, constants: entry.constants)
            iob += tIOB.iobContrib
            activity += tIOB.activityContrib
            if tIOB.iobContrib != 0 {
                if entry.insulin < 0.1 {
                    // bolus to represent temp basal, which can only be 0.05 or -0.05
                    basaliob += tIOB.iobContrib
                    netbasalinsulin += entry.insulin
                } else {
                    bolusiob += tIOB.iobContrib
                    bolusinsulin += entry.insulin
                }
            }
        }

        return IobTotal(
            iob: jsRound(iob, scale: 3),
            activity: jsRound(activity, scale: 4),
            basaliob: jsRound(basaliob, scale: 3),
            bolusiob: jsRound(bolusiob, scale: 3),
            netbasalinsulin: jsRound(netbasalinsulin, scale: 3),
            bolusinsulin: jsRound(bolusinsulin, scale: 3),
            time: now
        )
    }

    private static func bilinearIobTotal(
        treatments: [ComputedPumpHistoryEvent],
        profile: Profile,
        dia: Decimal,
        now: Date
    ) throws -> IobTotal {
        var iob = 0.0
        var basaliob = 0.0
        var bolusiob = 0.0
        var netbasalinsulin = 0.0
        var bolusinsulin = 0.0
        var activity = 0.0

        let diaAgo = now - Double(dia * 60 * 60) // convert to seconds
        let treatments = treatments.filter({ $0.timestamp <= now && $0.timestamp > diaAgo })
        for treatment in treatments {
            guard let tIOB = try iobCalc(treatment: treatment, time: now, dia: dia, profile: profile),
                  let insulin = treatment.insulin.map({ Double($0) })
            else {
                continue
            }
            iob += tIOB.iobContrib
            activity += tIOB.activityContrib
            if tIOB.iobContrib != 0 {
                if insulin < 0.1 {
                    // bolus to represent temp basal, which can only be 0.05 or -0.05
                    basaliob += tIOB.iobContrib
                    netbasalinsulin += insulin
                } else {
                    bolusiob += tIOB.iobContrib
                    bolusinsulin += insulin
                }
            }
        }

        return IobTotal(
            iob: jsRound(iob, scale: 3),
            activity: jsRound(activity, scale: 4),
            basaliob: jsRound(basaliob, scale: 3),
            bolusiob: jsRound(bolusiob, scale: 3),
            netbasalinsulin: jsRound(netbasalinsulin, scale: 3),
            bolusinsulin: jsRound(bolusinsulin, scale: 3),
            time: now
        )
    }
}
