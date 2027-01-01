import Foundation
import Testing

@testable import Trio

@Suite("Watch Log Ingest Tests") struct WatchLogIngestTests {
    /// The time `WatchLogIngest` reads, moved on by hand.
    private final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        func advance(hours: Double) { now = now.addingTimeInterval(hours * 3600) }
    }

    private final class Fixture {
        let clock = Clock()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let suiteName: String
        let defaults: UserDefaults
        let sink: InMemoryLogSink
        let ingest: WatchLogIngest

        init() throws {
            let suiteName = "WatchLogIngestTests.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suiteName) ?? .standard
            self.suiteName = suiteName
            let sink = InMemoryLogSink()
            self.defaults = defaults
            self.sink = sink
            let clock = self.clock
            ingest = WatchLogIngest(defaults: defaults, sink: { sink }, now: { clock.now })
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        deinit {
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: suiteName)
        }

        func received(_ entries: [WatchLogEntry], installID: String = "install-a") throws -> (URL, [String: Any]) {
            let url = directory.appendingPathComponent("\(UUID().uuidString).jsonl")
            try WatchLogEntry.jsonLines(entries).write(to: url)
            return (url, Self.metadata(entries, installID: installID))
        }

        func stage(_ entries: [WatchLogEntry], installID: String = "install-a") throws -> WatchLogIngest.Batch {
            let (url, metadata) = try received(entries, installID: installID)
            return try #require(WatchLogIngest.stage(url, metadata: metadata, into: directory.appendingPathComponent("staged")))
        }

        static func metadata(_ entries: [WatchLogEntry], installID: String) -> [String: Any] {
            [
                WatchLogTransfer.marker: WatchLogTransfer.version,
                WatchLogTransfer.firstSeq: NSNumber(value: entries.first?.seq ?? 1),
                WatchLogTransfer.lastSeq: NSNumber(value: entries.last?.seq ?? 1),
                WatchLogTransfer.watchBuild: "1.0 (1)",
                WatchLogTransfer.installID: installID
            ]
        }
    }

    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    private static func entries(_ seqs: ClosedRange<UInt64>) -> [WatchLogEntry] {
        seqs.map {
            WatchLogEntry(
                seq: $0,
                date: start.addingTimeInterval(Double($0) / 4),
                level: .info,
                category: .connectivity,
                message: "entry \($0)"
            )
        }
    }

    @Test("A batch arriving after a newer one is still stored; the ack waits for the gap") func lateBatch() async throws {
        let fixture = try Fixture()
        _ = await fixture.ingest.ingest(try fixture.stage(Self.entries(1 ... 10)))
        // the newest lines arrive while an earlier, stuck batch is still on its way
        let newer = try fixture.stage(Self.entries(51 ... 80))
        let older = try fixture.stage(Self.entries(11 ... 50))
        let firstAck = await fixture.ingest.ingest(newer)
        let secondAck = await fixture.ingest.ingest(older)

        let messages = Set(fixture.sink.snapshot().map(\.message))
        #expect(messages == Set((1 ... 80).map { "entry \($0)" }))
        #expect(firstAck == 10)
        #expect(secondAck == 80)
    }

    @Test("A resent batch over stored entries above a gap stores nothing twice") func resendAboveGap() async throws {
        let fixture = try Fixture()
        _ = await fixture.ingest.ingest(try fixture.stage(Self.entries(1 ... 10)))
        _ = await fixture.ingest.ingest(try fixture.stage(Self.entries(21 ... 30)))
        let ack = await fixture.ingest.ingest(try fixture.stage(Self.entries(11 ... 30)))

        let messages = fixture.sink.snapshot().map(\.message)
        #expect(messages.count == 30)
        #expect(Set(messages).count == 30)
        #expect(ack == 30)
    }

    @Test("A resend sent after the ack gives up what the watch no longer has") func resendGivesUpPruned() async throws {
        let fixture = try Fixture()
        _ = await fixture.ingest.ingest(try fixture.stage(Self.entries(1 ... 10)))
        var newer = try fixture.stage(Self.entries(21 ... 30))
        newer.sentAfter = 20
        #expect(await fixture.ingest.ingest(newer) == 10)
        // the watch resends from its ack, 10; 11...15 are gone from its ring
        var resend = try fixture.stage(Self.entries(16 ... 30))
        resend.sentAfter = 10
        #expect(await fixture.ingest.ingest(resend) == 30)
    }

    @Test("A late original batch, sent after a higher seq, gives nothing up") func lateOriginalKeepsGap() async throws {
        let fixture = try Fixture()
        _ = await fixture.ingest.ingest(try fixture.stage(Self.entries(1 ... 10)))
        var newer = try fixture.stage(Self.entries(31 ... 40))
        newer.sentAfter = 30
        #expect(await fixture.ingest.ingest(newer) == 10)
        var middle = try fixture.stage(Self.entries(21 ... 30))
        middle.sentAfter = 20
        #expect(await fixture.ingest.ingest(middle) == 10)
    }

    @Test("A cut-off resend gives nothing up: the watch still has the rest") func cutOffResendKeepsGap() async throws {
        let fixture = try Fixture()
        _ = await fixture.ingest.ingest(try fixture.stage(Self.entries(1 ... 10)))
        let staged = try fixture.stage(Self.entries(16 ... 30))
        // the file claims 16...40, only 16...30 arrived
        let cut = WatchLogIngest.Batch(file: staged.file, installID: staged.installID, firstSeq: 16, lastSeq: 40, sentAfter: 10)
        #expect(await fixture.ingest.ingest(cut) == 10)
    }

    // MARK: - Giving a gap up

    private func messages(_ fixture: Fixture) -> Set<String> {
        Set(fixture.sink.snapshot().map(\.message))
    }

    @Test("A gap given up after 6 hours: the ack goes on, the missing entries are still stored when they come")
    func givenUpGapStillStored() async throws {
        let fixture = try Fixture()
        _ = await fixture.ingest.ingest(try fixture.stage(Self.entries(1 ... 10)))
        #expect(await fixture.ingest.ingest(try fixture.stage(Self.entries(51 ... 80))) == 10)
        fixture.clock.advance(hours: 7)
        #expect(await fixture.ingest.ingest(try fixture.stage(Self.entries(81 ... 100))) == 100)
        #expect(await fixture.ingest.ingest(try fixture.stage(Self.entries(11 ... 50))) == 100)
        #expect(messages(fixture) == Set((1 ... 100).map { "entry \($0)" }))
        #expect(fixture.sink.snapshot().count == 100)
    }

    @Test("A gap that is filling waits again from its progress, and nothing above it is dropped")
    func fillingGapWaitsAgain() async throws {
        let fixture = try Fixture()
        _ = await fixture.ingest.ingest(try fixture.stage(Self.entries(1 ... 10)))
        _ = await fixture.ingest.ingest(try fixture.stage(Self.entries(51 ... 80)))
        fixture.clock.advance(hours: 7)
        #expect(await fixture.ingest.ingest(try fixture.stage(Self.entries(11 ... 30))) == 30)
        #expect(await fixture.ingest.ingest(try fixture.stage(Self.entries(31 ... 50))) == 80)
        #expect(messages(fixture) == Set((1 ... 80).map { "entry \($0)" }))
    }

    @Test("Part of a given-up gap arriving later is stored; the rest still waits to be stored")
    func givenUpGapInParts() async throws {
        let fixture = try Fixture()
        _ = await fixture.ingest.ingest(try fixture.stage(Self.entries(1 ... 10)))
        _ = await fixture.ingest.ingest(try fixture.stage(Self.entries(51 ... 80)))
        fixture.clock.advance(hours: 7)
        _ = await fixture.ingest.ingest(try fixture.stage(Self.entries(81 ... 90)))
        _ = await fixture.ingest.ingest(try fixture.stage(Self.entries(11 ... 20)))
        _ = await fixture.ingest.ingest(try fixture.stage(Self.entries(11 ... 50)))
        #expect(fixture.sink.snapshot().count == 90)
        #expect(messages(fixture) == Set((1 ... 90).map { "entry \($0)" }))
    }

    @Test("Before 6 hours nothing is given up") func gapWaits() async throws {
        let fixture = try Fixture()
        _ = await fixture.ingest.ingest(try fixture.stage(Self.entries(1 ... 10)))
        _ = await fixture.ingest.ingest(try fixture.stage(Self.entries(51 ... 80)))
        fixture.clock.advance(hours: 5)
        #expect(await fixture.ingest.ingest(try fixture.stage(Self.entries(81 ... 100))) == 10)
    }

    // MARK: - First contact

    @Test("A new phone starts at the watch's acknowledgement: an older batch arriving second is stored")
    func newPhoneNewerFirst() async throws {
        let fixture = try Fixture()
        var newer = try fixture.stage(Self.entries(51 ... 80))
        newer.acked = 0
        newer.sentAfter = 50
        #expect(await fixture.ingest.ingest(newer) == 0)
        var older = try fixture.stage(Self.entries(1 ... 50))
        older.acked = 0
        older.sentAfter = 0
        #expect(await fixture.ingest.ingest(older) == 80)
        #expect(messages(fixture) == Set((1 ... 80).map { "entry \($0)" }))
    }

    @Test("A new phone with a watch that acknowledged entries elsewhere waits only for the rest")
    func newPhoneAckedElsewhere() async throws {
        let fixture = try Fixture()
        var newer = try fixture.stage(Self.entries(51 ... 80))
        newer.acked = 40
        newer.sentAfter = 50
        #expect(await fixture.ingest.ingest(newer) == 40)
        #expect(await fixture.ingest.ingest(try fixture.stage(Self.entries(41 ... 50))) == 80)
    }

    @Test("An older watch that doesn't send its acknowledgement: what is below the first file is still stored")
    func newPhoneOlderWatch() async throws {
        let fixture = try Fixture()
        #expect(await fixture.ingest.ingest(try fixture.stage(Self.entries(51 ... 80))) == 80)
        #expect(await fixture.ingest.ingest(try fixture.stage(Self.entries(1 ... 50))) == 80)
        #expect(messages(fixture) == Set((1 ... 80).map { "entry \($0)" }))
    }

    @Test("The watch's acknowledgement comes with the file's metadata") func stagesAcked() throws {
        let fixture = try Fixture()
        let entries = Self.entries(5 ... 9)
        let (url, metadata) = try fixture.received(entries)
        var withAcked = metadata
        withAcked[WatchLogTransfer.acked] = NSNumber(value: 4)
        let batch = try #require(WatchLogIngest.stage(url, metadata: withAcked, into: fixture.directory.appendingPathComponent("s")))
        #expect(batch.acked == 4)
        try? FileManager.default.removeItem(at: batch.file)
    }

    @Test("Holes and removing seqs from runs") func holesAndRemoving() {
        #expect(WatchLogIngest.holes(above: 10, below: [12 ... 20, 31 ... 40]) == [11 ... 11, 21 ... 30])
        #expect(WatchLogIngest.holes(above: 10, below: [11 ... 20]) == [])
        #expect(WatchLogIngest.removing([11, 15, 16, 30], from: [11 ... 20, 30 ... 30]) == [12 ... 14, 17 ... 20])
    }

    @Test("A first batch on a new phone starts the run where the watch is") func newPhone() async throws {
        let fixture = try Fixture()
        let ack = await fixture.ingest.ingest(try fixture.stage(Self.entries(500 ... 520)))
        #expect(ack == 520)
    }

    @Test("Runs and merging") func ranges() {
        #expect(WatchLogIngest.ranges(of: [3, 4, 5, 9]) == [3 ... 5, 9 ... 9])
        #expect(WatchLogIngest.merged([9 ... 12, 1 ... 4, 5 ... 6]) == [1 ... 6, 9 ... 12])
        #expect(WatchLogIngest.contains([1 ... 6, 9 ... 12], 10))
        #expect(!WatchLogIngest.contains([1 ... 6, 9 ... 12], 7))
    }

    @Test("Overlapping batches arriving together are stored once") func overlappingBatches() async throws {
        let fixture = try Fixture()
        let batches = try [Self.entries(1 ... 40), Self.entries(1 ... 60), Self.entries(21 ... 80)].map { try fixture.stage($0) }

        // All queued before the first one is awaited
        let stores = batches.map { fixture.ingest.enqueue($0) }
        var acks: [UInt64] = []
        for store in stores {
            acks.append(await store.value)
        }

        let messages = fixture.sink.snapshot().map(\.message)
        #expect(messages == (1 ... 80).map { "entry \($0)" })
        #expect(acks == [40, 60, 80])
    }

    @Test("Files received back to back are stored in the order they arrive") func receivesInOrder() async throws {
        let fixture = try Fixture()
        let files = try (0 ..< 50).map { index in
            let first = UInt64(index * 2 + 1)
            return try fixture.received(Self.entries(first ... first + 1))
        }
        let last = try fixture.stage(Self.entries(101 ... 102))

        for (url, metadata) in files {
            fixture.ingest.receive(url, metadata: metadata)
        }
        // Stored after everything received before it
        let ack = await fixture.ingest.ingest(last)

        #expect(ack == 102)
        #expect(fixture.sink.snapshot().map(\.message) == (1 ... 102).map { "entry \($0)" })
    }

    @Test("Entries survive a JSON lines round trip with millisecond dates") func codecRoundTrip() {
        let entries = WatchLogEntry.Level.allCases.enumerated().map { index, level in
            WatchLogEntry(
                seq: UInt64(index + 1),
                date: Self.start.addingTimeInterval(Double(index) * 0.25),
                level: level,
                category: WatchLogEntry.Category.allCases[index % WatchLogEntry.Category.allCases.count],
                message: "message \(index) with \"quotes\"\nand a newline"
            )
        }
        var data = WatchLogEntry.jsonLines(entries)
        data.append(Data(#"{"seq":99,"le"#.utf8))

        #expect(WatchLogEntry.entries(fromJSONLines: data) == entries)

        let precise = WatchLogEntry(
            seq: 1,
            date: Self.start.addingTimeInterval(0.123),
            level: .debug,
            category: .data,
            message: ""
        )
        let decoded = WatchLogEntry.entries(fromJSONLines: WatchLogEntry.jsonLines([precise])).first
        #expect(abs((decoded?.date.timeIntervalSince(precise.date)) ?? 1) < 0.0005)
    }

    @Test("Ingested entries keep their level, category and date") func mapsRecords() async throws {
        let fixture = try Fixture()
        let levels: [(WatchLogEntry.Level, LogLevel)] = [
            (.debug, .debug), (.info, .info), (.warning, .warning), (.error, .error), (.fault, .fault)
        ]
        let entries = levels.enumerated().map { index, pair in
            WatchLogEntry(
                seq: UInt64(index + 1),
                date: Self.start.addingTimeInterval(Double(index) + 0.5),
                level: pair.0,
                category: index == 0 ? .bolus : .treatments,
                message: "message \(index)"
            )
        }

        let ack = try await fixture.ingest.ingest(fixture.stage(entries))

        let records = fixture.sink.snapshot()
        #expect(ack == 5)
        #expect(records.map(\.level) == levels.map(\.1))
        #expect(records.map(\.category) == ["Watch/Bolus"] + Array(repeating: "Watch/Treatments", count: 4))
        #expect(records.map(\.timestamp) == entries.map(\.date))
        #expect(records.map(\.message) == entries.map(\.message))
        #expect(records.allSatisfy { $0.file == "Watch" })
    }

    @Test("Repeated and overlapping batches are ingested once per install") func dedupes() async throws {
        let fixture = try Fixture()

        let acks = try await [
            fixture.ingest.ingest(fixture.stage(Self.entries(1 ... 3))),
            fixture.ingest.ingest(fixture.stage(Self.entries(1 ... 3))),
            fixture.ingest.ingest(fixture.stage(Self.entries(2 ... 5))),
            fixture.ingest.ingest(fixture.stage(Self.entries(1 ... 2), installID: "install-b"))
        ]
        #expect(acks == [3, 3, 5, 2])

        let messages = fixture.sink.snapshot().map(\.message)
        #expect(messages == ["entry 1", "entry 2", "entry 3", "entry 4", "entry 5", "entry 1", "entry 2"])

        let sink = fixture.sink
        let relaunched = WatchLogIngest(defaults: fixture.defaults, sink: { sink })
        let ack = try await relaunched.ingest(fixture.stage(Self.entries(4 ... 6)))
        #expect(ack == 6)
        #expect(fixture.sink.snapshot().map(\.message).suffix(1) == ["entry 6"])
    }

    @Test("A cut-off file is acknowledged only up to its last complete entry") func acksParsedEntries() async throws {
        let fixture = try Fixture()
        let url = fixture.directory.appendingPathComponent("cut.jsonl")
        var data = WatchLogEntry.jsonLines(Self.entries(1 ... 3))
        data.append(Data(#"{"seq":4,"lev"#.utf8))
        try data.write(to: url)
        let metadata = Fixture.metadata(Self.entries(1 ... 4), installID: "install-a")
        let batch = try #require(
            WatchLogIngest
                .stage(url, metadata: metadata, into: fixture.directory.appendingPathComponent("staged"))
        )

        let ack = await fixture.ingest.ingest(batch)

        #expect(ack == 3)
        #expect(fixture.sink.snapshot().map(\.message) == ["entry 1", "entry 2", "entry 3"])
    }

    @Test("Staging copies the file and removes it after ingest") func stagesCopy() async throws {
        let fixture = try Fixture()
        let (url, metadata) = try fixture.received(Self.entries(1 ... 2))

        let staging = fixture.directory.appendingPathComponent("staged")
        let batch = try #require(WatchLogIngest.stage(url, metadata: metadata, into: staging))
        try FileManager.default.removeItem(at: url)
        #expect(batch.installID == "install-a")
        #expect(batch.firstSeq == 1 && batch.lastSeq == 2)

        await fixture.ingest.ingest(batch)
        #expect(fixture.sink.snapshot().count == 2)
        #expect(!FileManager.default.fileExists(atPath: batch.file.path))
    }

    @Test("Files without valid metadata or over the size limit are rejected") func rejectsInvalidFiles() throws {
        let fixture = try Fixture()
        let staging = fixture.directory.appendingPathComponent("staged")
        let (url, metadata) = try fixture.received(Self.entries(1 ... 2))

        var wrongVersion = metadata
        wrongVersion[WatchLogTransfer.marker] = 2
        var noInstall = metadata
        noInstall[WatchLogTransfer.installID] = nil
        var reversed = metadata
        reversed[WatchLogTransfer.firstSeq] = NSNumber(value: 5)
        var noLastSeq = metadata
        noLastSeq[WatchLogTransfer.lastSeq] = nil

        for invalid in [nil, [:], wrongVersion, noInstall, reversed, noLastSeq] as [[String: Any]?] {
            #expect(WatchLogIngest.stage(url, metadata: invalid, into: staging) == nil)
        }

        let oversized = fixture.directory.appendingPathComponent("oversized.jsonl")
        try Data(count: WatchLogTransfer.maxFileSize + 1).write(to: oversized)
        #expect(WatchLogIngest.stage(oversized, metadata: metadata, into: staging) == nil)

        let missing = fixture.directory.appendingPathComponent("missing.jsonl")
        #expect(WatchLogIngest.stage(missing, metadata: metadata, into: staging) == nil)
    }

    @Test("Legacy string payloads still become watch records in order") func parsesLegacyLines() {
        let received = Date(timeIntervalSince1970: 2_000_000_000)
        let payload = """
        [2026-01-02T03:04:05+0000] [WatchState.swift:12] send() → first
        no timestamp here

        [2026-01-02T03:04:06+0000] [WatchLogger.swift:40] flush() → third
        """

        let records = WatchLogIngest.legacyRecords(from: payload, receivedAt: received)

        #expect(records.map(\.message) == [
            "[WatchState.swift:12] send() → first",
            "no timestamp here",
            "[WatchLogger.swift:40] flush() → third"
        ])
        #expect(records.allSatisfy { $0.category == "Watch/Legacy" && $0.level == .debug && $0.file == "Watch" })
        #expect(records.map(\.timestamp) == [
            Date(timeIntervalSince1970: 1_767_323_045),
            received,
            Date(timeIntervalSince1970: 1_767_323_046)
        ])
    }
}
