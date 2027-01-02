import Foundation
import Testing
@testable import Trio

/// Which of the watch's own readings it sends the phone (`WatchReadingsToPhone.readingsToSend`).
@Suite("Watch readings to the phone") @MainActor struct WatchReadingsToPhoneTests {
    private let now = Date()

    private func reading(minutesAgo: Double) -> BloodGlucose {
        let date = now.addingTimeInterval(-minutesAgo * 60)
        return BloodGlucose(
            sgv: 120,
            direction: .flat,
            date: Decimal(Int64(date.timeIntervalSince1970 * 1000)),
            dateString: date,
            glucose: 120,
            type: "sgv"
        )
    }

    private func minutesAgo(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

    private func send(own: [BloodGlucose], phoneNewest: Date?, phoneOwn: Date?, sentUpTo: Date? = nil) -> [Date] {
        WatchReadingsToPhone.readingsToSend(own: own, phoneNewest: phoneNewest, phoneOwn: phoneOwn, sentUpTo: sentUpTo)
            .map(\.dateString)
    }

    @Test("Nothing while the phone's own CGM keeps up") func phoneKeepsUp() {
        let own = [reading(minutesAgo: 5), reading(minutesAgo: 0)]
        #expect(send(own: own, phoneNewest: minutesAgo(5), phoneOwn: minutesAgo(5)).isEmpty)
    }

    @Test("Nothing before the phone has said what it has") func noWordFromPhone() {
        #expect(send(own: [reading(minutesAgo: 0)], phoneNewest: nil, phoneOwn: nil).isEmpty)
    }

    @Test("The readings the phone missed, the newest too once the phone has stopped reading")
    func phoneStopped() {
        let own = [15, 10, 5, 0].map { reading(minutesAgo: $0) }
        #expect(send(own: own, phoneNewest: minutesAgo(15), phoneOwn: minutesAgo(15)) == [10, 5, 0].map(minutesAgo))
    }

    @Test("The reading just taken waits while the phone still reads itself; older gaps go")
    func newestWaitsForPhone() {
        let own = [15, 10, 5, 0].map { reading(minutesAgo: $0) }
        // the phone's newest is a backfill of an old gap, but its own CGM delivered 2 min ago
        #expect(send(own: own, phoneNewest: minutesAgo(15), phoneOwn: minutesAgo(2)) == [10, 5].map(minutesAgo))
    }

    @Test("Readings already sent go only once") func sentOnce() {
        let own = [15, 10, 5, 0].map { reading(minutesAgo: $0) }
        #expect(
            send(own: own, phoneNewest: minutesAgo(15), phoneOwn: minutesAgo(15), sentUpTo: minutesAgo(5))
                == [minutesAgo(0)]
        )
    }

    @Test("The phone's copy a few seconds off the watch's counts as the same reading") func sameReading() {
        let own = [reading(minutesAgo: 5), reading(minutesAgo: 0)]
        #expect(send(own: own, phoneNewest: minutesAgo(0.5), phoneOwn: minutesAgo(10)).isEmpty)
    }

    @Test("Nothing is sent while the phone reads the G7 through the Dexcom app") func dexcomAppMode() {
        #expect(WatchReadingsToPhone.phoneUsesDexcomApp(["sessionMode": "eavesdropping"]))
        #expect(!WatchReadingsToPhone.phoneUsesDexcomApp(["sessionMode": "direct"]))
        #expect(!WatchReadingsToPhone.phoneUsesDexcomApp(nil))
    }
}
