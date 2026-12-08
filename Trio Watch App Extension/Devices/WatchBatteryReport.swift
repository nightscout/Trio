import Foundation
import WatchConnectivity
import WatchKit

/// Reports the watch's battery to the phone for its Nightscout device status, while the phone's setting is on: when
/// the level or charging changes, else every 30 min, on a reading of the watch's own, a background refresh or the app
/// coming to the front.
enum WatchBatteryReport {
    private static var last: (percent: Int, charging: Bool, at: Date)?
    static let resendAfter: TimeInterval = 30 * 60

    static func sendIfChanged(now: Date = Date()) {
        guard WatchState.shared.watchBatteryToNightscout else { return }
        let device = WKInterfaceDevice.current()
        if !device.isBatteryMonitoringEnabled { device.isBatteryMonitoringEnabled = true }
        guard device.batteryLevel >= 0 else { return }
        let percent = Int((device.batteryLevel * 100).rounded())
        let charging = device.batteryState == .charging || device.batteryState == .full
        if let last, last.percent == percent, last.charging == charging, now.timeIntervalSince(last.at) < resendAfter { return }
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let report: [String: Any] = ["percent": percent, "charging": charging, "date": now.timeIntervalSince1970]
        do {
            // latest wins: a report not yet delivered is replaced, not queued
            try WCSession.default.updateApplicationContext([WatchMessageKeys.watchBattery: report])
            last = (percent, charging, now)
        } catch {
            WatchLogger.shared.warning(.data, "Watch battery not reported to the phone", error: error)
        }
    }
}
