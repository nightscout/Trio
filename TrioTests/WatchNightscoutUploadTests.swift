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
}
