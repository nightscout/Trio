import Foundation
import Testing
@testable import Trio

@Suite("Watch battery in the device status") struct WatchBatteryTests {
    @Test("The watch's battery goes into the device status while it is under an hour old") func watchBattery() {
        WatchBattery.store(["percent": 42, "charging": true, "date": Date().timeIntervalSince1970])
        #expect(WatchBattery.latest?.battery == 42)
        #expect(WatchBattery.latest?.isCharging == true)
        WatchBattery.store(["percent": 42, "charging": false, "date": Date().addingTimeInterval(-2 * 60 * 60).timeIntervalSince1970])
        #expect(WatchBattery.latest == nil)
    }
}
