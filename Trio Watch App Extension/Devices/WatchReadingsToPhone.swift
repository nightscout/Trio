import Foundation
import WatchConnectivity

/// Gives the phone the readings the watch read itself (Read on Apple Watch) that the phone's own CGM missed, so Trio's
/// history, Nightscout and followers have no gap. The phone's CGM can be Trio's direct link or the Dexcom app it listens
/// to; the watch reads through the sensor's watch slot either way.
///
/// Nothing is sent while the phone's own readings come: only readings newer than the phone's newest, and the reading
/// just taken only once the phone has already missed one, so in normal use there is no traffic and the phone's copy
/// stays its own. Sent with `sendMessage` while the phone is reachable, otherwise queued with `transferUserInfo`,
/// which watchOS delivers when it can (also with the watch app in the background). The phone decides what a reading
/// may do by its age when it arrives (`FetchGlucoseManager.newGlucoseFromWatch`).
@MainActor final class WatchReadingsToPhone {
    static let shared = WatchReadingsToPhone()

    private static let lastSentKey = "WatchReadingsToPhone.lastSent"
    /// The phone's copy of a reading carries a timestamp a few seconds apart from the watch's.
    private static let sameReading: TimeInterval = 60
    /// The phone's newest reading this much older than the watch's: the phone missed at least one (G7: every 5 min).
    private static let phoneMissedOne: TimeInterval = 7 * 60

    /// The newest reading handed to WatchConnectivity for the phone.
    private var lastSent: Date? {
        get { UserDefaults.standard.object(forKey: Self.lastSentKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: Self.lastSentKey) }
    }

    private init() {}

    /// After each reading of the watch's own. `own`: the watch's readings, oldest first; `phoneNewest`: the newest
    /// reading the phone has sent (its own CGM's, or one it took from the watch).
    /// `phoneOwn`: when the phone's own CGM last delivered a reading, if the phone says.
    func offer(own: [BloodGlucose], phoneNewest: Date?, phoneOwn: Date? = nil) {
        // without word from the phone yet (just launched) the watch can't tell what it lacks
        guard let phoneNewest, let newest = own.last?.dateString else { return }
        let sentUpTo = lastSent ?? .distantPast
        // A tester with the Dexcom app, 5 December: once the phone had stored a reading from the watch, its newest
        // looked like the watch's, and the watch sent every reading after, beside the phone's own (all left out as
        // doubles). The phone says when its own CGM last delivered; without that, its newest counts as its own while
        // it is newer than what the watch gave it.
        let phoneReadsItself = phoneOwn.map { newest.timeIntervalSince($0) < Self.phoneMissedOne }
            ?? (phoneNewest > sentUpTo.addingTimeInterval(Self.sameReading)
                && newest.timeIntervalSince(phoneNewest) < Self.phoneMissedOne)
        let missing = own.filter { reading in
            reading.dateString > phoneNewest.addingTimeInterval(Self.sameReading)
                && reading.dateString > sentUpTo
                // the reading just taken: the phone's own copy is likely on its way
                && (reading.dateString < newest || !phoneReadsItself)
        }
        guard let sentNewest = missing.last?.dateString else { return }

        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }

        let payload: [[Any]] = missing.compactMap { reading in
            guard let value = reading.glucose ?? reading.sgv else { return nil }
            return [reading.dateString.timeIntervalSince1970, value, reading.direction?.rawValue ?? ""]
        }
        guard !payload.isEmpty else { return }
        let message: [String: Any] = [WatchMessageKeys.watchReadings: payload]
        lastSent = sentNewest

        let gap = Int(newest.timeIntervalSince(phoneNewest) / 60)
        if session.isReachable {
            WatchLogger.shared.info(
                .data,
                "Sending the phone \(payload.count) reading(s) it lacks (its newest is \(gap) min older)"
            )
            session.sendMessage(message, replyHandler: nil) { error in
                WatchLogger.shared.warning(.data, "Readings for the phone not sent directly; queued instead", error: error)
                WCSession.default.transferUserInfo(message)
            }
        } else {
            WatchLogger.shared.info(.data, "Queuing \(payload.count) reading(s) for the phone (its newest is \(gap) min older)")
            session.transferUserInfo(message)
        }
    }
}
