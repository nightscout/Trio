import Foundation

public enum TempBasalFunctionError: LocalizedError, Equatable {
    case invalidBasalRateOnProfile

    public var errorDescription: String? {
        switch self {
        case .invalidBasalRateOnProfile:
            return "The currentBasal, maxBasal, or maxDailyBasal wasn't set on Profile"
        }
    }
}

enum TempBasalFunctions {
    /// A basal rate in U/hr to the milliunit, with JS `Math.round`. Every rate a pump can deliver
    /// is a multiple of 0.001 U/hr, so this only drops binary error: a pump's 0.57 reaches the
    /// algorithm as `Decimal(0.57)`, 0.56999999999999998976, or back from storage through
    /// `doubleValue` as 0.5700000000000001, and both come out as 0.57.
    static func roundRate(_ rate: Decimal) -> Decimal {
        rate.jsRounded(scale: 3)
    }

    /// Rounds a basal rate down to the nearest rate the paired pump can deliver, mirroring
    /// `PumpManager.roundToSupportedBasalRate`, which is applied again at enactment.
    static func roundBasal(profile: Profile, basalRate: Decimal) -> Decimal {
        // no pump paired: leave the rate alone beyond keeping reason strings readable
        guard !profile.supportedBasalRates.isEmpty else {
            return basalRate.rounded(scale: 3, roundingMode: .down)
        }

        return profile.supportedBasalRates.lazy.filter { $0 <= basalRate }.max() ?? 0
    }

    /// defines the max safe basal rate given a profile
    static func getMaxSafeBasalRate(profile: Profile) throws -> Decimal {
        // use default values if either of these are NaN
        let maxDailySafetyMultiplier = profile.maxDailySafetyMultiplier.isNaN ? 3 : profile.maxDailySafetyMultiplier
        let currentBasalSafetyMultiplier = profile.currentBasalSafetyMultiplier.isNaN ? 4 : profile.currentBasalSafetyMultiplier

        guard let currentBasal = profile.currentBasal, let maxDailyBasal = profile.maxDailyBasal,
              let maxBasal = profile.maxBasal
        else {
            throw TempBasalFunctionError.invalidBasalRateOnProfile
        }

        return min(
            maxBasal,
            maxDailySafetyMultiplier * maxDailyBasal,
            currentBasalSafetyMultiplier * currentBasal
        )
    }

    static func setTempBasal(
        rate: Decimal,
        duration: Decimal,
        profile: Profile,
        determination: Determination,
        currentTemp: TempBasal
    ) throws -> Determination {
        var determination = determination
        let maxSafeBasal = try getMaxSafeBasalRate(profile: profile)

        var rate = rate
        if rate < 0 {
            rate = 0
        } else if rate > maxSafeBasal {
            rate = maxSafeBasal
        }

        let suggestedRate = roundBasal(profile: profile, basalRate: rate)

        if Decimal(currentTemp.duration) > (duration - 10),
           currentTemp.duration <= 120,
           suggestedRate <= currentTemp.rate * 1.2,
           suggestedRate >= currentTemp.rate * 0.8,
           duration > 0
        {
            determination
                .reason += " \(currentTemp.duration)m left and \(currentTemp.rate) ~ req \(suggestedRate)U/hr: no temp required"
            return determination
        }

        if suggestedRate == profile.currentBasal {
            if profile.skipNeutralTemps {
                if currentTemp.duration > 0 {
                    determination
                        .reason = determination.reason +
                        ". Suggested rate is same as profile rate, a temp basal is active, canceling current temp"
                    determination.duration = 0
                    determination.rate = 0
                    return determination
                } else {
                    determination
                        .reason = determination.reason +
                        ". Suggested rate is same as profile rate, no temp basal is active, doing nothing"
                    return determination
                }
            } else {
                determination.reason = determination.reason + ". Setting neutral temp basal of \(profile.currentBasal ?? 0)U/hr"
                determination.duration = duration
                determination.rate = suggestedRate
                return determination
            }
        } else {
            determination.duration = duration
            determination.rate = suggestedRate
            return determination
        }
    }
}
