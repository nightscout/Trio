import Foundation
import Testing
@testable import Trio

@Suite("Watch Nightscout upload") struct WatchNightscoutUploadTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test("Credentials travel to the watch and back") func credentialsRoundTrip() throws {
        let credentials = WatchNightscoutCredentials(url: try #require(URL(string: "https://ns.example.org")), secretHash: "abc")
        var state = WatchState(date: now)
        state.watchNightscout = credentials
        let payload = BaseWatchManager.watchStateToDictionary(from: state)
        let sent = try #require(payload[WatchMessageKeys.watchNightscout] as? [String: String])
        #expect(WatchNightscoutCredentials(dictionary: sent) == credentials)
    }

    @Test("Without credentials the watch is told to forget them") func noCredentials() {
        let payload = BaseWatchManager.watchStateToDictionary(from: WatchState(date: now))
        let sent = payload[WatchMessageKeys.watchNightscout] as? [String: String]
        #expect(sent == [:])
        #expect(WatchNightscoutCredentials(dictionary: [:]) == nil)
    }

    @Test("The upload setting is off unless set") func settingDefault() throws {
        let settings = try JSONDecoder().decode(TrioSettings.self, from: Data("{}".utf8))
        #expect(!settings.uploadWatchReadingsToNightscout)
    }

    @Test("The watch's battery goes into the device status while it is under an hour old") func watchBattery() {
        WatchBattery.store(["percent": 42, "charging": true, "date": Date().timeIntervalSince1970])
        #expect(WatchBattery.latest?.battery == 42)
        #expect(WatchBattery.latest?.isCharging == true)
        WatchBattery.store(["percent": 42, "charging": false, "date": Date().addingTimeInterval(-2 * 60 * 60).timeIntervalSince1970])
        #expect(WatchBattery.latest == nil)
    }

    private func reading(at date: Date) -> BloodGlucose {
        BloodGlucose(
            sgv: 120,
            direction: .flat,
            date: Decimal(date.timeIntervalSince1970 * 1000),
            dateString: date,
            glucose: 120,
            type: "sgv"
        )
    }

    @Test("The phone leaves out a reading the watch uploaded a few seconds apart") func sameReadingLeftOut() {
        let phone = reading(at: now)
        let left = BaseNightscoutManager.readings([phone], notIn: [now.addingTimeInterval(-3)])
        #expect(left.isEmpty)
    }

    @Test("The next reading, 5 minutes later, still goes up") func nextReadingKept() {
        let next = reading(at: now.addingTimeInterval(5 * 60))
        let left = BaseNightscoutManager.readings([next], notIn: [now])
        #expect(left.map(\.dateString) == [next.dateString])
    }

    @Test("Only the readings Nightscout lacks are kept") func mixedBatch() {
        let batch = (0 ..< 4).map { reading(at: now.addingTimeInterval(Double($0) * 5 * 60)) }
        // the watch uploaded the second and the third, 4 s and 2 s off
        let existing = [now.addingTimeInterval(5 * 60 + 4), now.addingTimeInterval(10 * 60 - 2)]
        let left = BaseNightscoutManager.readings(batch, notIn: existing)
        #expect(left.map(\.dateString) == [batch[0].dateString, batch[3].dateString])
    }

    @Test("With nothing in Nightscout every reading goes up") func emptyNightscout() {
        let batch = (0 ..< 3).map { reading(at: now.addingTimeInterval(Double($0) * 5 * 60)) }
        #expect(BaseNightscoutManager.readings(batch, notIn: []).count == 3)
    }
}
