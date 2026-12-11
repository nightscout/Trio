import Foundation

/// The watch's last battery report, kept for the Nightscout device status while it is under an hour old.
enum WatchBatteryStore {
    static let key = "trio.watchBattery"
    static let maxAge: TimeInterval = 60 * 60

    static func store(_ payload: [String: Any]) {
        guard let percent = (payload["percent"] as? NSNumber)?.intValue,
              let date = payload["date"] as? TimeInterval
        else { return }
        let charging = payload["charging"] as? Bool ?? false
        UserDefaults.standard.set(["percent": percent, "charging": charging, "date": date], forKey: key)
    }

    static var latest: WatchBattery? {
        guard let saved = UserDefaults.standard.dictionary(forKey: key),
              let percent = (saved["percent"] as? NSNumber)?.intValue,
              let seconds = saved["date"] as? TimeInterval
        else { return nil }
        let date = Date(timeIntervalSince1970: seconds)
        guard Date().timeIntervalSince(date) < maxAge else { return nil }
        return WatchBattery(battery: percent, isCharging: saved["charging"] as? Bool ?? false, timestamp: date)
    }
}
