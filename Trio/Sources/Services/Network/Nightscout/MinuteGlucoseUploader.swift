import Foundation
import LibreLoop
import LoopKit
import LoopKitUI
import Swinject

/// Uploads the FreeStyle Libre 3 / 3+ minute readings that LibreLoop does not forward to Trio.
///
/// The sensor measures every minute, but LibreLoop forwards only about every fifth reading to Trio,
/// and only those are stored, used by the algorithm and uploaded. When "Upload 1-Minute Glucose" is on,
/// this uploader sends the readings in between to Nightscout with Trio's own glucose upload, marked with
/// `device: "Trio-LibreLoop-1min"`, so Nightscout and follower apps can show a reading every minute.
///
/// The minute readings never go into Trio's glucose store, and Trio leaves them out when it reads
/// glucose back from Nightscout (see `NightscoutAPI.fetchLastGlucose`).
protocol MinuteGlucoseUploader: AnyObject {
    /// Called whenever the CGM manager is set or replaced; listens only to LibreLoop.
    func attach(to cgmManager: CGMManagerUI?)
}

/// LibreLoop delivers state observer callbacks on the main thread, so queueing and scheduling
/// all happen on the main actor. The network upload is awaited inside a `Task`, which suspends
/// without blocking the main thread.
@MainActor
final class BaseMinuteGlucoseUploader: MinuteGlucoseUploader, Injectable {
    @Injected() private var settingsManager: SettingsManager!
    @Injected() private var nightscoutManager: NightscoutManager!

    private var queue = MinuteGlucoseQueue()
    private var uploadInFlight = false
    private var consecutiveFailures = 0
    private var nextAttemptAt = Date.distantPast

    private weak var observedManager: LibreLoopCGMManager?

    nonisolated init(resolver: Resolver) {
        injectServices(resolver)
    }

    private var isEnabled: Bool {
        settingsManager.settings.uploadMinuteGlucose
    }

    /// `PluginSource` can set `cgmManager` off the main thread; observer bookkeeping
    /// happens on the main actor.
    nonisolated func attach(to cgmManager: CGMManagerUI?) {
        let libreLoop = cgmManager as? LibreLoopCGMManager
        Task { @MainActor [weak self] in
            guard let self, self.observedManager !== libreLoop else { return }
            self.observedManager?.removeStateObserver(self)
            self.observedManager = libreLoop
            libreLoop?.addStateObserver(self)
        }
    }

    private func enqueue(_ reading: BloodGlucose) {
        guard queue.enqueue(reading) else { return }
        uploadIfNeeded()
    }

    private func uploadIfNeeded() {
        guard isEnabled, !uploadInFlight, Date() >= nextAttemptAt else { return }
        let batch = queue.nextBatch()
        guard !batch.isEmpty else { return }

        uploadInFlight = true
        Task { @MainActor [weak self, nightscoutManager] in
            do {
                let maybeSent = try await nightscoutManager?.uploadMinuteGlucose(batch)
                self?.finishUpload(batch: batch, sent: maybeSent ?? false)
            } catch {
                self?.finishUpload(batch: batch, sent: false, error: error)
            }
        }
    }

    private func finishUpload(batch: [BloodGlucose], sent: Bool, error: Error? = nil) {
        uploadInFlight = false
        if let error {
            consecutiveFailures += 1
            nextAttemptAt = Date().addingTimeInterval(MinuteGlucoseQueue.backoff(afterFailures: consecutiveFailures))
            warning(.nightscout, "Upload of \(batch.count) minute glucose readings failed, will retry", error: error)
        } else if sent {
            queue.markUploaded(batch)
            consecutiveFailures = 0
            nextAttemptAt = .distantPast
            uploadIfNeeded() // continue with the backlog, if any
        } else {
            // Nightscout upload or glucose upload is off: keep the readings and look again later.
            nextAttemptAt = Date().addingTimeInterval(MinuteGlucoseQueue.backoff(afterFailures: 5))
        }
    }
}

extension BaseMinuteGlucoseUploader: LibreLoopStateObserver {
    /// LibreLoop calls this on the main thread after every state change, including each new minute reading.
    func libreLoopCGMManager(
        _: LibreLoopCGMManager,
        didUpdate state: LibreLoopCGMManagerState,
        latestSample: LibreLoopGlucoseSample?
    ) {
        // Only live readings the sensor did not flag as faulty, and only the ones LibreLoop decided not to
        // forward: Trio uploads the forwarded ones itself. Until LibreLoop has decided (not forwarded and no
        // skip reason yet), wait: it notifies again once the outcome is set.
        guard isEnabled, let sample = latestSample, sample.source == .realtime, !sample.hasBlockingIssue,
              !sample.wasForwarded, sample.forwardSkipReason != nil
        else { return }

        // The ID scheme matches the `syncIdentifier` LibreLoop assigns to the samples it forwards,
        // so a given minute keeps one identity regardless of which path handled it.
        let reading = MinuteGlucoseQueue.reading(
            id: "libreloop-\(state.sensorSerial ?? "unknown")-\(sample.lifeCount)",
            mgdl: Int(sample.valueMgDL),
            date: sample.date,
            trend: Self.trendType(for: sample.trend)
        )
        enqueue(reading)
    }

    /// LibreLoop's trend in LoopKit terms, as LibreLoop reports it for the readings it forwards.
    static func trendType(for trend: LibreLoopGlucoseSample.Trend) -> GlucoseTrend? {
        switch trend {
        case .risingQuickly: return .upUp
        case .rising: return .up
        case .stable: return .flat
        case .falling: return .down
        case .fallingQuickly: return .downDown
        case .notDetermined: return nil
        }
    }
}

/// Minute readings waiting for upload: oldest first, without duplicates, at most 24 h while Nightscout is unreachable.
struct MinuteGlucoseQueue {
    /// `device` of every uploaded minute reading; Trio's own entries have no `device`.
    static let deviceName = "Trio-LibreLoop-1min"
    static let maxEntries = 1440
    static let batchLimit = 100
    /// LibreLoop notifies on every state change, not only on new readings.
    static let identifierMemory = 300

    private(set) var pending: [BloodGlucose] = []
    private(set) var recentIdentifiers: [String] = []

    /// A minute reading in Trio's glucose model, encoded like Trio's own uploads plus the `device` marker.
    static func reading(id: String, mgdl: Int, date: Date, trend: GlucoseTrend?) -> BloodGlucose {
        BloodGlucose(
            id: id,
            sgv: mgdl,
            direction: BloodGlucose.Direction(trendType: trend),
            date: Decimal(date.timeIntervalSince1970 * 1000).rounded(),
            dateString: date,
            glucose: mgdl,
            type: "sgv",
            device: deviceName
        )
    }

    static func isMinuteReading(_ glucose: BloodGlucose) -> Bool {
        glucose.device == deviceName
    }

    /// Delay before the next attempt after `failures` consecutive failures: 1, 2, 4, 8 min, capped at 15 min.
    static func backoff(afterFailures failures: Int) -> TimeInterval {
        guard failures > 0 else { return 0 }
        return min(15.0, pow(2.0, Double(min(failures, 5) - 1))) * 60
    }

    /// - Returns: `true` if the reading was added (not a recent duplicate).
    @discardableResult mutating func enqueue(_ reading: BloodGlucose, maxEntries: Int = Self.maxEntries) -> Bool {
        guard !recentIdentifiers.contains(reading.id) else { return false }
        recentIdentifiers.append(reading.id)
        if recentIdentifiers.count > Self.identifierMemory {
            recentIdentifiers.removeFirst(recentIdentifiers.count - Self.identifierMemory)
        }

        let index = pending.firstIndex { $0.dateString > reading.dateString } ?? pending.endIndex
        pending.insert(reading, at: index)
        if pending.count > maxEntries {
            pending.removeFirst(pending.count - maxEntries)
        }
        return true
    }

    func nextBatch(limit: Int = Self.batchLimit) -> [BloodGlucose] {
        Array(pending.prefix(max(0, limit)))
    }

    mutating func markUploaded(_ readings: [BloodGlucose]) {
        let uploaded = Set(readings.map(\.id))
        pending.removeAll { uploaded.contains($0.id) }
    }
}
