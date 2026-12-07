import Foundation

enum TherapySettingsUtil {
    /// Parses a time string of therapy setting entry into a `Date` object using either "HH:mm:ss" or "HH:mm" formats.
    /// This function ensures compatibility with time strings that may include or exclude seconds.
    ///
    /// - Parameter timeString: A string representing the time in "HH:mm:ss" or "HH:mm" format.
    /// - Returns: A `Date` object set to today’s date with the extracted time, or `nil` if parsing fails.
    static func parseTime(_ timeString: String) -> Date? {
        let formats = ["HH:mm:ss", "HH:mm"]
        for format in formats {
            let formatter = DateFormatter()
            formatter.dateFormat = format
            formatter.timeZone = TimeZone.current
            if let date = formatter.date(from: timeString) {
                return date
            }
        }
        return nil
    }

    /// The value of the schedule entry that covers the time of day of `now`, nil when none does.
    static func currentValue(of entries: [(start: String, value: Decimal)], at now: Date = Date()) -> Decimal? {
        let calendar = Calendar.current

        for (index, entry) in entries.enumerated() {
            guard let entryTime = parseTime(entry.start) else {
                warning(.bolus, "Skipped therapy setting entry with invalid start time \(entry.start)")
                continue
            }

            let entryComponents = calendar.dateComponents([.hour, .minute, .second], from: entryTime)
            let entryStartTime = calendar.date(
                bySettingHour: entryComponents.hour!,
                minute: entryComponents.minute!,
                second: entryComponents.second ?? 0,
                of: now
            )!

            let entryEndTime: Date
            if index < entries.count - 1, let nextEntryTime = parseTime(entries[index + 1].start) {
                let nextEntryComponents = calendar.dateComponents([.hour, .minute, .second], from: nextEntryTime)
                entryEndTime = calendar.date(
                    bySettingHour: nextEntryComponents.hour!,
                    minute: nextEntryComponents.minute!,
                    second: nextEntryComponents.second ?? 0,
                    of: now
                )!
            } else {
                entryEndTime = calendar.date(byAdding: .day, value: 1, to: entryStartTime)!
            }

            if now >= entryStartTime, now < entryEndTime {
                return entry.value
            }
        }
        return nil
    }
}
