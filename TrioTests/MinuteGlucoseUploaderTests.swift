import Foundation
import LoopKit
import Testing

@testable import Trio

@Suite("Minute glucose upload: reading format, Nightscout filter and queue") struct MinuteGlucoseUploaderTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func reading(_ lifeCount: Int, secondsFromStart: TimeInterval = 0, mgdl: Int = 100) -> BloodGlucose {
        MinuteGlucoseQueue.reading(
            id: "libreloop-SN1-\(lifeCount)",
            mgdl: mgdl,
            date: start.addingTimeInterval(secondsFromStart),
            trend: .flat
        )
    }

    // MARK: - Reading format

    @Test("A minute reading is a Trio sgv entry with the minute marker") func readingFields() {
        let value = reading(42, mgdl: 123)
        #expect(value.id == "libreloop-SN1-42")
        #expect(value.sgv == 123)
        #expect(value.glucose == 123)
        #expect(value.type == "sgv")
        #expect(value.direction == .flat)
        #expect(value.device == "Trio-LibreLoop-1min")
        #expect(value.date == 1_800_000_000_000)
        #expect(MinuteGlucoseQueue.isMinuteReading(value))
    }

    @Test("Timestamps use the same millisecond rounding as Trio's own uploads") func dateMilliseconds() {
        let date = Date(timeIntervalSince1970: 1_800_000_000.4567)
        #expect(MinuteGlucoseQueue.reading(id: "x", mgdl: 100, date: date, trend: nil).date ==
            Decimal(date.timeIntervalSince1970 * 1000).rounded())
    }

    @Test("LibreLoop trends map like the readings LibreLoop forwards", arguments: [
        (GlucoseTrend.upUp, BloodGlucose.Direction.singleUp),
        (GlucoseTrend.up, BloodGlucose.Direction.fortyFiveUp),
        (GlucoseTrend.flat, BloodGlucose.Direction.flat),
        (GlucoseTrend.down, BloodGlucose.Direction.fortyFiveDown),
        (GlucoseTrend.downDown, BloodGlucose.Direction.singleDown)
    ]) func directionMapping(trend: GlucoseTrend, expected: BloodGlucose.Direction) {
        #expect(MinuteGlucoseQueue.reading(id: "x", mgdl: 100, date: start, trend: trend).direction == expected)
    }

    @Test("Upload document: Trio's sgv fields plus device") func uploadEncoding() throws {
        let data = try JSONCoding.encoder.encode([reading(7, mgdl: 140)])
        let object = try #require((try JSONSerialization.jsonObject(with: data) as? [[String: Any]])?.first)
        #expect(object["device"] as? String == "Trio-LibreLoop-1min")
        #expect(object["type"] as? String == "sgv")
        #expect(object["sgv"] as? Int == 140)
        #expect((object["date"] as? NSNumber)?.int64Value == 1_800_000_000_000)
        #expect(object["direction"] as? String == "Flat")
    }

    @Test("Trio's own entries still upload without a device field") func ownEntriesUnchanged() throws {
        let own = BloodGlucose(sgv: 110, direction: .flat, date: 1_800_000_000_000, dateString: start, glucose: 110, type: "sgv")
        let object = try #require(try JSONSerialization.jsonObject(with: JSONCoding.encoder.encode(own)) as? [String: Any])
        #expect(object["device"] == nil)
        #expect(!MinuteGlucoseQueue.isMinuteReading(own))
    }

    @Test("Entries read from Nightscout keep device, so minute readings can be left out") func nightscoutFilter() throws {
        let json = Data(#"""
        [{"_id":"a","sgv":120,"date":1800000000000,"dateString":"2027-01-15T08:00:00.000Z","type":"sgv","device":"Trio-LibreLoop-1min"},
         {"_id":"b","sgv":118,"date":1799999700000,"dateString":"2027-01-15T07:55:00.000Z","type":"sgv"},
         {"_id":"c","sgv":117,"date":1799999640000,"dateString":"2027-01-15T07:54:00.000Z","type":"sgv","device":"xDrip-DexcomG6"}]
        """#.utf8)
        let entries = try JSONCoding.decoder.decode([BloodGlucose].self, from: json)
        #expect(entries.map(\.device) == ["Trio-LibreLoop-1min", nil, "xDrip-DexcomG6"])
        #expect(entries.filter { !MinuteGlucoseQueue.isMinuteReading($0) }.map(\.legacyId) == ["b", "c"])
    }

    // MARK: - Queue

    @Test("Queue ignores duplicates and keeps oldest first") func queueDedupAndOrder() {
        var queue = MinuteGlucoseQueue()
        let added10 = queue.enqueue(reading(10, secondsFromStart: 600))
        let added8 = queue.enqueue(reading(8, secondsFromStart: 480))
        let added9 = queue.enqueue(reading(9, secondsFromStart: 540))
        let addedDuplicate = queue.enqueue(reading(9, secondsFromStart: 540))
        #expect(added10 && added8 && added9)
        #expect(!addedDuplicate)
        #expect(queue.pending.map(\.id) == ["libreloop-SN1-8", "libreloop-SN1-9", "libreloop-SN1-10"])
    }

    @Test("Queue drops the oldest readings above the cap") func queueCap() {
        var queue = MinuteGlucoseQueue()
        for lifeCount in 1 ... 5 {
            queue.enqueue(reading(lifeCount, secondsFromStart: TimeInterval(lifeCount) * 60), maxEntries: 3)
        }
        #expect(queue.pending.map(\.id) == ["libreloop-SN1-3", "libreloop-SN1-4", "libreloop-SN1-5"])
    }

    @Test("Uploaded readings leave the queue and are not enqueued again") func queueUpload() {
        var queue = MinuteGlucoseQueue()
        for lifeCount in 1 ... 4 {
            queue.enqueue(reading(lifeCount, secondsFromStart: TimeInterval(lifeCount) * 60))
        }
        let batch = queue.nextBatch(limit: 2)
        #expect(batch.map(\.id) == ["libreloop-SN1-1", "libreloop-SN1-2"])
        queue.markUploaded(batch)
        #expect(queue.pending.map(\.id) == ["libreloop-SN1-3", "libreloop-SN1-4"])
        let enqueuedAgain = queue.enqueue(reading(1, secondsFromStart: 60))
        #expect(!enqueuedAgain)
    }

    @Test("Backoff grows 1, 2, 4, 8 min and caps at 15 min") func backoff() {
        #expect(MinuteGlucoseQueue.backoff(afterFailures: 0) == 0)
        #expect(MinuteGlucoseQueue.backoff(afterFailures: 1) == 60)
        #expect(MinuteGlucoseQueue.backoff(afterFailures: 2) == 120)
        #expect(MinuteGlucoseQueue.backoff(afterFailures: 4) == 480)
        #expect(MinuteGlucoseQueue.backoff(afterFailures: 5) == 900)
        #expect(MinuteGlucoseQueue.backoff(afterFailures: 50) == 900)
    }

    @Test("Setting is off by default and survives decoding") func settingDefault() throws {
        #expect(TrioSettings().uploadMinuteGlucose == false)
        var settings = TrioSettings()
        settings.uploadMinuteGlucose = true
        let decoded = try JSONCoding.decoder.decode(TrioSettings.self, from: JSONCoding.encoder.encode(settings))
        #expect(decoded.uploadMinuteGlucose)
    }
}
