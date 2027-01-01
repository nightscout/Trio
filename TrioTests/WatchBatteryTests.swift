import Foundation
import Testing
@testable import Trio

@Suite("Watch battery in the device status", .serialized) struct WatchBatteryTests {
    @Test("The watch's battery goes into the device status while it is under an hour old") func watchBattery() {
        defer { UserDefaults.standard.removeObject(forKey: WatchBatteryStore.key) }
        WatchBatteryStore.store(["percent": 42, "charging": true, "date": Date().timeIntervalSince1970])
        #expect(WatchBatteryStore.latest?.battery == 42)
        #expect(WatchBatteryStore.latest?.isCharging == true)
        WatchBatteryStore
            .store(["percent": 42, "charging": false, "date": Date().addingTimeInterval(-2 * 60 * 60).timeIntervalSince1970])
        #expect(WatchBatteryStore.latest == nil)
    }
}
