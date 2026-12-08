import Foundation
import WatchConnectivity

/// Gives the phone the readings the watch read itself (Read on Apple Watch) that the phone's own CGM missed, so Trio's
/// history, Nightscout and followers have no gap; the phone decides what each may do by its age on arrival.
@MainActor final class WatchReadingsToPhone {
    static let shared = WatchReadingsToPhone()

    private static let lastSentKey = "WatchReadingsToPhone.lastSent"
    /// The phone's copy of a reading carries a timestamp a few seconds apart from the watch's.
    static let sameReading: TimeInterval = 60
    /// The phone's newest reading this much older than the watch's: the phone missed at least one (G7: every 5 min).
    static let phoneMissedOne: TimeInterval = 7 * 60

    /// The newest reading handed to WatchConnectivity for the phone.
    private var lastSent: Date? {
        get { UserDefaults.standard.object(forKey: Self.lastSentKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: Self.lastSentKey) }
    }

    private init() {}

    /// The readings to send: newer than the phone's newest and than those sent, and the one just taken only while the
    /// phone doesn't read the sensor itself. `own` oldest first; `phoneOwn`: when the phone's own CGM last delivered.
    static func readingsToSend(
        own: [BloodGlucose],
        phoneNewest: Date?,
        phoneOwn: Date?,
        sentUpTo: Date?
    ) -> [BloodGlucose] {
        // without word from the phone yet (just launched) the watch can't tell what it lacks
        guard let phoneNewest, let newest = own.last?.dateString else { return [] }
        let sentUpTo = sentUpTo ?? .distantPast
        // a phone that doesn't say: its newest counts as its own while newer than what the watch gave it
        let phoneReadsItself = phoneOwn.map { newest.timeIntervalSince($0) < phoneMissedOne }
            ?? (phoneNewest > sentUpTo.addingTimeInterval(sameReading)
                && newest.timeIntervalSince(phoneNewest) < phoneMissedOne)
        return own.filter { reading in
            reading.dateString > phoneNewest.addingTimeInterval(sameReading)
                && reading.dateString > sentUpTo
                && (reading.dateString < newest || !phoneReadsItself)
        }
    }

    /// After each reading of the watch's own; `sensor`: the sensor the watch reads, which the phone checks.
    func offer(own: [BloodGlucose], phoneNewest: Date?, phoneOwn: Date? = nil, sensor: String?) {
        let missing = Self.readingsToSend(own: own, phoneNewest: phoneNewest, phoneOwn: phoneOwn, sentUpTo: lastSent)
        guard let sentNewest = missing.last?.dateString, let sensor, let phoneNewest else { return }

        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }

        let payload: [[Any]] = missing.compactMap { reading in
            guard let value = reading.glucose ?? reading.sgv else { return nil }
            return [reading.dateString.timeIntervalSince1970, value, reading.direction?.rawValue ?? ""]
        }
        guard !payload.isEmpty else { return }
        let message: [String: Any] = [WatchMessageKeys.watchReadings: payload, WatchMessageKeys.watchReadingsSensor: sensor]
        lastSent = sentNewest

        let gap = Int(sentNewest.timeIntervalSince(phoneNewest) / 60)
        if session.isReachable {
            WatchLogger.shared.info(.data, "Sending the phone \(payload.count) reading(s) it lacks (its newest is \(gap) min older)")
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
