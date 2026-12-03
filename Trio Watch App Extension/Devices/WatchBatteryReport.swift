import Foundation
import WatchConnectivity
import WatchKit

enum WatchBatteryReport {
    private static var last: (percent: Int, charging: Bool, at: Date)?

    static func sendIfChanged(now: Date = Date()) {
        let device = WKInterfaceDevice.current()
        if !device.isBatteryMonitoringEnabled { device.isBatteryMonitoringEnabled = true }
        guard device.batteryLevel >= 0 else { return }
        let percent = Int((device.batteryLevel * 100).rounded())
        let charging = device.batteryState == .charging || device.batteryState == .full
        if let last, last.percent == percent, last.charging == charging, now.timeIntervalSince(last.at) < 30 * 60 { return }
        let session = WCSession.default
        guard WCSession.isSupported(), session.activationState == .activated else { return }
        last = (percent, charging, now)
        let report: [String: Any] = ["percent": percent, "charging": charging, "date": now.timeIntervalSince1970]
        // outstandingUserInfoTransfers can block the main thread
        DispatchQueue.global(qos: .utility).async {
            for transfer in session.outstandingUserInfoTransfers where transfer.userInfo[WatchMessageKeys.watchBattery] != nil {
                transfer.cancel()
            }
            session.transferUserInfo([WatchMessageKeys.watchBattery: report])
        }
    }
}
