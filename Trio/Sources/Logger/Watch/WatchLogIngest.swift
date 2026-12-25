import Foundation
import os
import WatchConnectivity

final class WatchLogIngest: @unchecked Sendable {
    static let shared = WatchLogIngest()

    struct Batch: Sendable {
        let file: URL
        let installID: String
        let firstSeq: UInt64
        let lastSeq: UInt64
        /// The seq the watch sent this file after, on a send's first file (newer watches only)
        var sentAfter: UInt64? = nil
    }

    static let categoryPrefix = "Watch/"
    static let requestTimeout: Duration = .seconds(2)
    private static let lastSeqKey = "WatchLogIngest.lastSeq"
    /// Entries stored above an unbroken run, by install: [[first, last], ...], and since when the gap below them waits.
    private static let aheadKey = "WatchLogIngest.ahead"
    private static let gapSinceKey = "WatchLogIngest.gapSince"
    /// How long a gap waits for the watch to send its missing entries (it resends what isn't acknowledged when a
    /// transfer fails or is stuck, at its relaunch and when logs are shared) before the entries above it count as the
    /// new unbroken run.
    static let gapWait: TimeInterval = 6 * 60 * 60

    private let defaults: UserDefaults
    private let sink: () -> any LogSink
    private let queue = DispatchQueue(label: "WatchLogIngest.queue", qos: .utility)
    private let ingestedBatches = OSAllocatedUnfairLock(initialState: 0)
    private let lastStore = OSAllocatedUnfairLock<Task<UInt64, Never>?>(initialState: nil)

    init(defaults: UserDefaults = .standard, sink: @escaping () -> any LogSink = { TrioLogger.sink }) {
        self.defaults = defaults
        self.sink = sink
    }

    static var stagingDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("WatchLogs", isDirectory: true)
    }

    // Runs inside session(_:didReceive:); the system deletes the received file once that returns
    static func stage(_ file: URL, metadata: [String: Any]?, into directory: URL = stagingDirectory) -> Batch? {
        guard let metadata,
              (metadata[WatchLogTransfer.marker] as? NSNumber)?.intValue == WatchLogTransfer.version,
              let installID = metadata[WatchLogTransfer.installID] as? String, !installID.isEmpty,
              let firstSeq = (metadata[WatchLogTransfer.firstSeq] as? NSNumber)?.uint64Value,
              let lastSeq = (metadata[WatchLogTransfer.lastSeq] as? NSNumber)?.uint64Value,
              firstSeq <= lastSeq,
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= WatchLogTransfer.maxFileSize
        else { return nil }

        let staged = directory.appendingPathComponent("\(UUID().uuidString).jsonl")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: file, to: staged)
        } catch {
            warning(.watch, "Copying a received watch log file failed", error: error)
            return nil
        }
        let sentAfter = (metadata[WatchLogTransfer.sentAfter] as? NSNumber)?.uint64Value
        return Batch(file: staged, installID: installID, firstSeq: firstSeq, lastSeq: lastSeq, sentAfter: sentAfter)
    }

    // Returns the seq to acknowledge to the watch, once the records are stored
    @discardableResult func ingest(_ batch: Batch) async -> UInt64 {
        await enqueue(batch).value
    }

    // Takes the batch's place in line before returning. The seq filter skips everything up to the last stored entry, so a
    // batch stored ahead of an earlier one would drop the earlier entries and still acknowledge them
    func enqueue(_ batch: Batch) -> Task<UInt64, Never> {
        // The watch resends unacknowledged entries, so batches overlap; storing them one at a time keeps the seq filter exact
        lastStore.withLock { previous in
            let store = Task(priority: .utility) { [previous] in
                _ = await previous?.value
                return await self.store(batch)
            }
            previous = store
            return store
        }
    }

    /// Stores the entries this phone doesn't have yet, also those that arrive after newer ones: batches can arrive out of
    /// order, and a stuck earlier one often arrives last (24 December: a day of the watch's lines dropped because a newer
    /// batch had raised the high-water mark first). The acknowledgement is the end of the unbroken run, so the watch
    /// resends what is missing below it.
    private func store(_ batch: Batch, now: Date = Date()) async -> UInt64 {
        defer { try? FileManager.default.removeItem(at: batch.file) }
        let (previous, ahead) = queue.sync { (lastSeq(for: batch.installID), aheadRanges(for: batch.installID)) }
        let data = (try? Data(contentsOf: batch.file)) ?? Data()
        var seen = Set<UInt64>()
        let parsed = WatchLogEntry.entries(fromJSONLines: data)
        // the whole file arrived: its last entry is there
        let complete = parsed.contains { $0.seq == batch.lastSeq }
        let fresh = parsed
            .filter { $0.seq > previous && !Self.contains(ahead, $0.seq) && seen.insert($0.seq).inserted }
            .sorted { $0.seq < $1.seq }
        let sink = self.sink()
        fresh.map(Self.record).forEach(sink.accept)
        await sink.flush()

        // Only what was parsed and stored; a cut-off file gets the rest resent
        let ack = queue.sync {
            var last = lastSeq(for: batch.installID)
            let savedRanges = aheadRanges(for: batch.installID)
            // nothing known for this install (a new phone, a reinstall): the watch has acknowledged entries before
            // this batch, which it won't send again
            if last == 0, savedRanges.isEmpty, batch.firstSeq > 1 {
                last = batch.firstSeq - 1
            }
            // the watch sent this after a seq this phone has: it has nothing between that and this file any more
            // (pruned), so that gap is given up at once. A late original batch was sent after a higher seq, and a
            // cut-off file may still have entries the watch would resend: neither gives anything up
            if let after = batch.sentAfter, after <= last, complete, batch.firstSeq > last + 1 {
                let missing = batch.firstSeq - last - 1
                warning(.watch, "Watch log: \(missing) of the watch's entries are no longer on the watch; going on without them")
                last = batch.firstSeq - 1
            }
            let lastBefore = last
            var ranges = Self.merged(savedRanges + Self.ranges(of: fresh.map(\.seq)))
            while let first = ranges.first, first.lowerBound <= last + 1 {
                last = max(last, first.upperBound)
                ranges.removeFirst()
            }
            var gapSince = gapStart(for: batch.installID)
            if ranges.isEmpty {
                gapSince = nil
            } else if gapSince.map({ now.timeIntervalSince($0) > Self.gapWait }) == true,
                      let top = ranges.last?.upperBound
            {
                let missing = (ranges.first?.lowerBound ?? last + 1) - last - 1
                warning(.watch, "Watch log: \(missing) or more of the watch's entries never arrived; going on without them")
                last = top
                ranges = []
                gapSince = nil
            } else if gapSince == nil || last > lastBefore {
                // a new gap, or the lowest one filled and the next one waits from now
                gapSince = now
            }
            save(last: last, ahead: ranges, gapSince: gapSince, for: batch.installID)
            return last
        }
        ingestedBatches.withLock { $0 += 1 }
        return ack
    }

    private func aheadRanges(for installID: String) -> [ClosedRange<UInt64>] {
        let all = defaults.dictionary(forKey: Self.aheadKey) as? [String: [[NSNumber]]] ?? [:]
        return (all[installID] ?? []).compactMap { pair in
            guard pair.count == 2, pair[0].uint64Value <= pair[1].uint64Value else { return nil }
            return pair[0].uint64Value ... pair[1].uint64Value
        }
    }

    private func gapStart(for installID: String) -> Date? {
        let all = defaults.dictionary(forKey: Self.gapSinceKey) as? [String: Double] ?? [:]
        return all[installID].map { Date(timeIntervalSince1970: $0) }
    }

    private func save(last: UInt64, ahead: [ClosedRange<UInt64>], gapSince: Date?, for installID: String) {
        var lastSeqs = defaults.dictionary(forKey: Self.lastSeqKey) as? [String: NSNumber] ?? [:]
        lastSeqs[installID] = NSNumber(value: last)
        defaults.set(lastSeqs, forKey: Self.lastSeqKey)
        var aheads = defaults.dictionary(forKey: Self.aheadKey) as? [String: [[NSNumber]]] ?? [:]
        aheads[installID] = ahead.isEmpty ? nil : ahead.map { [NSNumber(value: $0.lowerBound), NSNumber(value: $0.upperBound)] }
        defaults.set(aheads, forKey: Self.aheadKey)
        var gaps = defaults.dictionary(forKey: Self.gapSinceKey) as? [String: Double] ?? [:]
        gaps[installID] = gapSince?.timeIntervalSince1970
        defaults.set(gaps, forKey: Self.gapSinceKey)
    }

    static func contains(_ ranges: [ClosedRange<UInt64>], _ seq: UInt64) -> Bool {
        ranges.contains { $0.contains(seq) }
    }

    /// Sorted seqs as runs: [3, 4, 5, 9] → [3...5, 9...9].
    static func ranges(of seqs: [UInt64]) -> [ClosedRange<UInt64>] {
        var result: [ClosedRange<UInt64>] = []
        for seq in seqs.sorted() {
            if let last = result.last, seq <= last.upperBound + 1 {
                result[result.count - 1] = last.lowerBound ... max(last.upperBound, seq)
            } else {
                result.append(seq ... seq)
            }
        }
        return result
    }

    static func merged(_ ranges: [ClosedRange<UInt64>]) -> [ClosedRange<UInt64>] {
        var result: [ClosedRange<UInt64>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, range.lowerBound <= last.upperBound + 1 {
                result[result.count - 1] = last.lowerBound ... max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }

    private func lastSeq(for installID: String) -> UInt64 {
        let lastSeqs = defaults.dictionary(forKey: Self.lastSeqKey) as? [String: NSNumber] ?? [:]
        return lastSeqs[installID]?.uint64Value ?? 0
    }

    func receive(_ file: URL, metadata: [String: Any]?) {
        guard metadata?[WatchLogTransfer.marker] != nil else { return }
        guard let batch = Self.stage(file, metadata: metadata) else {
            warning(.watch, "Rejected a watch log file with invalid metadata or over the size limit")
            return
        }
        // Not inside the task below: tasks can start in any order, and files must be stored as they arrive
        let store = enqueue(batch)
        Task.detached(priority: .utility) {
            let ack = await store.value
            Self.send([WatchLogTransfer.ack: NSNumber(value: ack), WatchLogTransfer.installID: batch.installID])
        }
    }

    // Asks the watch for its newest entries and waits briefly for them to land
    func requestLatest(timeout: Duration = requestTimeout) async {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        let before = ingestedBatches.withLock { $0 }
        Self.send([WatchLogTransfer.request: true])
        guard session.isReachable else { return }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
            if ingestedBatches.withLock({ $0 }) != before { return }
        }
    }

    private static func send(_ message: [String: Any]) {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        if session.isReachable {
            session.sendMessage(message, replyHandler: nil) { _ in
                session.transferUserInfo(message)
            }
        } else {
            session.transferUserInfo(message)
        }
    }

    static func record(_ entry: WatchLogEntry) -> LogRecord {
        LogRecord(
            timestamp: entry.date,
            level: entry.level.logLevel,
            category: categoryPrefix + entry.category.name,
            message: entry.message,
            file: "Watch",
            function: "",
            line: 0,
            launchID: LaunchID.current
        )
    }

    private static let legacyTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        return formatter
    }()

    // String payloads from watch builds before structured logging
    static func legacyRecords(from payload: String, receivedAt date: Date = Date()) -> [LogRecord] {
        payload.split(whereSeparator: \.isNewline).compactMap { line in
            var message = line.trimmingCharacters(in: .whitespaces)
            guard !message.isEmpty else { return nil }
            var timestamp = date
            if message.hasPrefix("["), let close = message.firstIndex(of: "]"),
               let parsed = legacyTimestampFormatter
               .date(from: String(message[message.index(after: message.startIndex) ..< close]))
            {
                timestamp = parsed
                message = message[message.index(after: close)...].trimmingCharacters(in: .whitespaces)
            }
            return LogRecord(
                timestamp: timestamp,
                level: .debug,
                category: categoryPrefix + "Legacy",
                message: message,
                file: "Watch",
                function: "",
                line: 0,
                launchID: LaunchID.current
            )
        }
    }
}

private extension WatchLogEntry.Level {
    var logLevel: LogLevel {
        switch self {
        case .debug: return .debug
        case .info: return .info
        case .warning: return .warning
        case .error: return .error
        case .fault: return .fault
        }
    }
}
