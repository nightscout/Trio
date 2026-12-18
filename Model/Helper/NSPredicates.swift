import CoreData
import Foundation

extension Date {
    static var startOfToday: Date {
        Calendar.current.startOfDay(for: Date())
    }

    static var oneDayAgoInMinutes: Date {
        Calendar.current.date(byAdding: .minute, value: -1440, to: Date())!
    }

    /// 34 hours ago: the period AndroidAPS smooths (24 h + 10 h maximum DIA).
    static var thirtyFourHoursAgo: Date {
        Date().addingTimeInterval(-34 * 3600)
    }

    static var oneDayAgo: Date {
        Calendar.current.date(byAdding: .day, value: -1, to: Date())!
    }

    static var oneHourAgo: Date {
        Calendar.current.date(byAdding: .minute, value: -60, to: Date())!
    }

    static var halfHourAgo: Date {
        Calendar.current.date(byAdding: .minute, value: -30, to: Date())!
    }

    /// Glucose dated after this is treated as corrupt. The 5-minute margin allows for clock drift.
    static var glucoseFutureLimit: Date {
        Date().addingTimeInterval(5 * 60)
    }

    static var twentyMinutesAgo: Date {
        Calendar.current.date(byAdding: .minute, value: -20, to: Date())!
    }

    static var twoHoursAgo: Date {
        Calendar.current.date(byAdding: .hour, value: -2, to: Date())!
    }

    static var fourHoursAgo: Date {
        Calendar.current.date(byAdding: .hour, value: -4, to: Date())!
    }

    static var sixHoursAgo: Date {
        Calendar.current.date(byAdding: .hour, value: -6, to: Date())!
    }

    static var oneWeekAgo: Date {
        Calendar.current.date(byAdding: .day, value: -7, to: Date())!
    }

    static var twoWeeksAgo: Date {
        Calendar.current.date(byAdding: .day, value: -14, to: Date())!
    }

    static var oneMonthAgo: Date {
        Calendar.current.date(byAdding: .month, value: -1, to: Date())!
    }

    static var threeMonthsAgo: Date {
        Calendar.current.date(byAdding: .month, value: -3, to: Date())!
    }
}

extension NSPredicate {
    static let all = NSPredicate(format: "TRUEPREDICATE")

    static let none = NSPredicate(format: "FALSEPREDICATE")

    /// GlucoseStored rows from a sensor, excluding manual entries.
    static let cgmGlucose = NSPredicate(format: "isManual == NO")

    /// Excludes GlucoseStored rows dated in the future, so a corrupt reading can't become the latest one.
    static var glucoseNotInFuture: NSPredicate {
        NSPredicate(format: "date <= %@", Date.glucoseFutureLimit as NSDate)
    }

    /// The glucose smoothing fetch window.
    static var predicateForThirtyFourHoursAgo: NSPredicate {
        let date = Date.thirtyFourHoursAgo
        return NSPredicate(format: "date >= %@", date as NSDate)
    }

    static var predicateForOneDayAgo: NSPredicate {
        let date = Date.oneDayAgo
        return NSPredicate(format: "date >= %@", date as NSDate)
    }

    /// For entities keyed on `startDate` (OverrideRunStored, TempTargetRunStored).
    static var predicateForStartDateOneDayAgo: NSPredicate {
        let date = Date.oneDayAgo
        return NSPredicate(format: "startDate >= %@", date as NSDate)
    }

    static func predicateForStartDate(since date: Date) -> NSPredicate {
        NSPredicate(format: "startDate >= %@", date as NSDate)
    }

    static var carbsHistory: NSPredicate {
        let date = Date.oneDayAgo
        return NSPredicate(format: "date >= %@ AND carbs > 0", date as NSDate)
    }

    static var predicateForOneHourAgo: NSPredicate {
        let date = Date.oneHourAgo
        return NSPredicate(format: "date >= %@", date as NSDate)
    }

    static var predicateFor30MinAgo: NSPredicate {
        let date = Date.halfHourAgo
        return NSPredicate(format: "date >= %@", date as NSDate)
    }

    static var predicateFor20MinAgo: NSPredicate {
        let date = Date.twentyMinutesAgo
        return NSPredicate(format: "date >= %@", date as NSDate)
    }

    static var predicateFor30MinAgoForDetermination: NSPredicate {
        let date = Date.halfHourAgo
        return NSPredicate(format: "deliverAt >= %@", date as NSDate)
    }

    static var predicateFor120MinAgo: NSPredicate {
        let date = Date.twoHoursAgo
        return NSPredicate(format: "date >= %@", date as NSDate)
    }

    static var predicateForFourHoursAgo: NSPredicate {
        let date = Date.fourHoursAgo
        return NSPredicate(format: "date >= %@", date as NSDate)
    }

    static var predicateForSixHoursAgo: NSPredicate {
        let date = Date.sixHoursAgo
        return NSPredicate(format: "date >= %@", date as NSDate)
    }

    static func predicateForDateBetween(start: Date, end: Date) -> NSPredicate {
        NSPredicate(format: "date >= %@ AND date <= %@", start as NSDate, end as NSDate)
    }

    static func predicateForDeliverAtBetween(start: Date, end: Date) -> NSPredicate {
        NSPredicate(format: "deliverAt >= %@ AND deliverAt <= %@", start as NSDate, end as NSDate)
    }

    static func predicateForTimestampBetween(start: Date, end: Date) -> NSPredicate {
        NSPredicate(format: "timestamp >= %@ AND timestamp <= %@", start as NSDate, end as NSDate)
    }
}
