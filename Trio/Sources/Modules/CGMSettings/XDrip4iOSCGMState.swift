import CoreFoundation
import Foundation
import LoopKit

// App-group CGM metadata shared by Settings and Home.
struct XDrip4iOSCGMState {
    struct RecentReading: Identifiable {
        let date: Date
        let glucoseMgDl: Int

        var id: Date { date }
    }

    struct Producer {
        let appName: String?
        let version: String?
    }

    struct Source {
        let mode: String?
        let kind: String?
        let expectedReadingIntervalSeconds: Double?
        let lastCommunicationAt: Date?
    }

    struct Sensor {
        let state: String?
        let type: String?
        let model: String?
        let serialNumber: String?
        let startedAt: Date?
        let warmupEndsAt: Date?
        let expiresAt: Date?
        let graceEndsAt: Date?
    }

    struct Transmitter {
        struct Battery {
            let value: Double
            let unit: String?
        }

        let identifier: String?
        let battery: Battery?
    }

    let producer: Producer?
    let source: Source?
    let sensor: Sensor?
    let qualityCode: String?
    let transmitter: Transmitter?
    let calibrationState: String?
    let recentReadings: [RecentReading]
    let generatedAt: Date
    let glucoseAt: Date?

    var lifecycleEnd: Date? { sensor?.lifecycleEnd }

    struct Presentation {
        let title: String
        let message: String
        let icon: String
        let severity: CgmDisplayStatus
        var isWarmingUp = false
        var showOnHome = true
        // Home has no separate heading, so short calibration messages need their context included.
        var homeMessage: String?

        var homeHighlight: CgmDisplayState? {
            guard showOnHome else { return nil }
            return CgmDisplayState(
                localizedMessage: homeMessage ?? message,
                imageName: icon,
                status: severity,
                isWarmingUp: isWarmingUp,
                alwaysShow: true
            )
        }
    }

    func presentation(at now: Date) -> Presentation? {
        let stateTitle = String(localized: "Sensor State")
        let warningIcon = "exclamationmark.triangle.fill"
        // Terminal states take precedence even when their last communication is old.
        switch sensor?.state {
        case "failed",
             "stopped":
            return .init(
                title: stateTitle,
                message: Self.displayCode(sensor?.state ?? ""),
                icon: warningIcon,
                severity: .critical
            )
        case "expired":
            return .init(
                title: stateTitle,
                message: String(localized: "CGM Sensor Expired"),
                icon: warningIcon,
                severity: .critical
            )
        default: break
        }
        if sensor?.hasExpired(at: now) == true {
            return .init(
                title: stateTitle,
                message: String(localized: "CGM Sensor Expired"),
                icon: warningIcon,
                severity: .critical
            )
        }
        if calibrationState == "required" || calibrationState == "error" {
            let title = String(localized: "Calibration")
            let message = Self.displayCode(calibrationState ?? "")
            return .init(
                title: title,
                message: message,
                icon: "drop.circle.fill",
                severity: .warning,
                homeMessage: "\(title): \(message)"
            )
        }
        if let qualityCode {
            switch qualityCode {
            case "excess_noise",
                 "flatline",
                 "persistent_noise",
                 "sensor_error",
                 "temporary_sensor_issue":
                return .init(
                    title: String(localized: "Quality"),
                    message: Self.displayCode(qualityCode),
                    icon: warningIcon,
                    severity: qualityCode == "sensor_error" ? .critical : .warning
                )
            default: break
            }
        }
        if isStale(at: now) {
            return .init(
                title: stateTitle,
                message: String(localized: "Glucose Data Stale"),
                icon: warningIcon,
                severity: .warning
            )
        }
        if sensor?.state == "warmup" {
            return .init(
                title: stateTitle,
                message: String(localized: "Warming up"),
                icon: "hourglass",
                severity: .normal,
                isWarmingUp: true
            )
        }
        if sensor?.state == "not_started" {
            return .init(title: stateTitle, message: String(localized: "Not started"), icon: "hourglass", severity: .normal)
        }
        if sensor?.isInGrace(at: now) == true {
            return .init(title: stateTitle, message: String(localized: "Grace period"), icon: "clock", severity: .warning)
        }
        // An unfamiliar state is not itself a fault, and missing fields cannot establish good sensor health.
        guard sensor?.state == "active", qualityCode == "reliable",
              calibrationState == nil || ["current", "not_required"].contains(calibrationState ?? "")
        else { return nil }
        return .init(
            title: stateTitle,
            message: String(localized: "Active"),
            icon: "checkmark.circle.fill",
            severity: .normal,
            showOnHome: false
        )
    }

    func isStale(at now: Date) -> Bool {
        // Use the advertised cadence, with the conventional five-minute cadence only as a fallback.
        let threshold = max(2.4 * (source?.expectedReadingIntervalSeconds ?? 300), 180)
        if now.timeIntervalSince(generatedAt) > threshold { return true }
        if let contact = source?.lastCommunicationAt, now.timeIntervalSince(contact) > threshold { return true }
        if sensor?.state == "warmup", sensor?.warmupEndsAt.map({ now < $0 }) ?? true { return false }
        // Give the first expected glucose the same allowance after warmup as any later reading.
        let lastExpected = glucoseAt ?? recentReadings.first?.date ?? sensor?.warmupEndsAt ?? sensor?.startedAt ?? generatedAt
        return now.timeIntervalSince(lastExpected) > threshold
    }

    struct LifecycleProgress: DeviceLifecycleProgress {
        let percentComplete: Double
        let progressState: DeviceLifecycleProgressState
    }

    func lifecycleProgress(at now: Date) -> LifecycleProgress? {
        guard let sensor, sensor.state == nil || ["active", "grace", "warmup", "expired"].contains(sensor.state ?? ""),
              let interval = sensor.lifecycleInterval(at: now)
        else { return nil }
        let expired = sensor.state == "expired" || sensor.hasExpired(at: now)
        let warning = isStale(at: now) || (sensor.state != "warmup" && interval.end.timeIntervalSince(now) <= 48 * 60 * 60)
        return .init(
            percentComplete: Self.progress(from: interval.start, to: interval.end, at: now),
            progressState: expired ? .critical : warning ? .warning : .normalCGM
        )
    }

    static func displayCode(_ code: String) -> String {
        // Stable bridge codes are converted to Trio-owned display text only at the UI boundary.
        switch code {
        case "not_started": return String(localized: "Not started")
        case "warmup": return String(localized: "Warming up")
        case "active": return String(localized: "Active")
        case "grace": return String(localized: "Grace period")
        case "expired": return String(localized: "Expired")
        case "stopped": return String(localized: "Stopped")
        case "failed": return String(localized: "Failed")
        case "required": return String(localized: "Required")
        case "error": return String(localized: "Error")
        case "temporary_sensor_issue": return String(localized: "Temporary sensor issue")
        case "excess_noise": return String(localized: "Excess noise")
        case "persistent_noise": return String(localized: "Persistent noise")
        case "flatline": return String(localized: "Flatline")
        case "sensor_error": return String(localized: "Sensor error")
        default: return code.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func progress(from start: Date, to end: Date, at now: Date) -> Double {
        guard end > start else { return 0 }
        return min(max(now.timeIntervalSince(start) / end.timeIntervalSince(start), 0), 1)
    }
}

extension XDrip4iOSCGMState.Sensor {
    var showsLifecycleCountdown: Bool {
        state == nil || ["active", "grace", "warmup"].contains(state ?? "")
    }

    // A normal expiry date cannot tell us when an explicit grace period ends.
    var lifecycleEnd: Date? {
        state == "grace" ? graceEndsAt : graceEndsAt ?? expiresAt
    }

    func hasExpired(at now: Date) -> Bool {
        guard state == nil || ["active", "grace"].contains(state ?? ""),
              let end = lifecycleEnd
        else { return false }
        return now >= end
    }

    func isInGrace(at now: Date) -> Bool {
        // Never infer a grace period from the sensor model.
        if state == "grace" { return true }
        guard state == "active", let expiresAt, let graceEndsAt, graceEndsAt > expiresAt else { return false }
        return now >= expiresAt && now < graceEndsAt
    }

    func lifecycleInterval(at now: Date) -> (start: Date, end: Date)? {
        // Warmup is a separate phase; the complete sensor lifetime includes supplied grace.
        guard let startedAt, let end = state == "warmup" ? warmupEndsAt : lifecycleEnd,
              end > startedAt, startedAt <= now
        else { return nil }
        return (startedAt, end)
    }
}

// Decode defensively because xDrip4iOS and Trio can be upgraded or downgraded independently.
enum XDrip4iOSCGMMetadataDecoder {
    static let appGroupKey = "xDrip4iOSCGMMetadata"
    static let supportedSchemaVersion = 1
    static let futureTolerance: TimeInterval = .minutes(5)
    static let writeOrderTolerance: TimeInterval = 5

    static func decode(
        sharedDefaults: UserDefaults,
        readings: [AnyObject],
        source: String,
        parseDate: (String) -> Date?
    ) -> XDrip4iOSCGMState? {
        // Use the exact readings Trio received so the history and latest value cannot disagree.
        let recentReadings = readings.compactMap { reading -> XDrip4iOSCGMState.RecentReading? in
            if let readingSource = reading["from"] as? String, readingSource != source { return nil }
            guard let timestamp = reading["DT"] as? String,
                  let date = parseDate(timestamp),
                  let glucose = (reading["Value"] as? NSNumber)?.intValue
            else { return nil }
            return .init(date: date, glucoseMgDl: glucose)
        }
        .sorted { $0.date > $1.date }

        // No envelope is the normal readings-only behavior for an older producer.
        guard let data = sharedDefaults.data(forKey: appGroupKey),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let schemaVersion = integer(root["schemaVersion"]),
              schemaVersion == supportedSchemaVersion,
              let generatedAt = date(root["generatedAt"]),
              generatedAt <= Date().addingTimeInterval(futureTolerance)
        else { return nil }

        // Ignore leftover metadata once an older producer writes newer readings.
        if let newestReadingAt = recentReadings.first?.date,
           newestReadingAt > generatedAt.addingTimeInterval(writeOrderTolerance)
        {
            return nil
        }

        // Decode optional sections independently.
        let source = dictionary(root["source"]).map {
            XDrip4iOSCGMState.Source(
                mode: string($0["mode"]), kind: string($0["kind"]),
                expectedReadingIntervalSeconds: number($0["expectedReadingIntervalSeconds"]).flatMap { $0 > 0 ? $0 : nil },
                lastCommunicationAt: pastDate($0["lastCommunicationAt"])
            )
        }
        let producer = dictionary(root["producer"]).map {
            XDrip4iOSCGMState.Producer(
                appName: string($0["appName"]),
                version: string($0["version"])
            )
        }
        let sensor: XDrip4iOSCGMState.Sensor? = dictionary(root["sensor"]).flatMap {
            let sensor = XDrip4iOSCGMState.Sensor(
                state: string($0["state"]),
                type: string($0["type"]),
                model: string($0["model"]),
                serialNumber: string($0["serialNumber"]),
                startedAt: date($0["startedAt"]),
                warmupEndsAt: date($0["warmupEndsAt"]),
                expiresAt: date($0["expiresAt"]),
                graceEndsAt: date($0["graceEndsAt"])
            )
            guard sensor.state != nil || sensor.type != nil || sensor.model != nil || sensor.serialNumber != nil ||
                sensor.startedAt != nil || sensor.warmupEndsAt != nil || sensor.expiresAt != nil || sensor.graceEndsAt != nil
            else { return nil }
            return sensor
        }
        let transmitter: XDrip4iOSCGMState.Transmitter? = dictionary(root["transmitter"]).flatMap { transmitter in
            let battery: XDrip4iOSCGMState.Transmitter.Battery? = dictionary(transmitter["battery"]).flatMap {
                guard let value = number($0["value"]) else { return nil }
                return XDrip4iOSCGMState.Transmitter.Battery(value: value, unit: string($0["unit"]))
            }
            let identifier = string(transmitter["identifier"])
            guard identifier != nil || battery != nil else { return nil }
            return XDrip4iOSCGMState.Transmitter(identifier: identifier, battery: battery)
        }
        // Do not associate retained readings from the previous sensor with the current metadata.
        let associatedReadings = sensor?.startedAt.map { start in
            recentReadings.filter { $0.date >= start }
        } ?? recentReadings
        return XDrip4iOSCGMState(
            producer: producer,
            source: source,
            sensor: sensor,
            qualityCode: dictionary(root["latestData"]).flatMap { string($0["qualityCode"]) },
            transmitter: transmitter,
            calibrationState: dictionary(root["calibration"]).flatMap { string($0["state"]) },
            recentReadings: associatedReadings,
            generatedAt: generatedAt,
            glucoseAt: dictionary(root["latestData"]).flatMap { pastDate($0["glucoseAt"]) }.flatMap { glucoseAt in
                if let start = sensor?.startedAt, glucoseAt < start { return nil }
                return glucoseAt
            }
        )
    }

    private static func dictionary(_ value: Any?) -> [String: Any]? { value as? [String: Any] }
    private static func string(_ value: Any?) -> String? { value as? String }
    private static func number(_ value: Any?) -> Double? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite else { return nil }
        return value.doubleValue
    }

    private static func integer(_ value: Any?) -> Int? { number(value).flatMap(Int.init(exactly:)) }
    private static func date(_ value: Any?) -> Date? { number(value).map(Date.init(timeIntervalSince1970:)) }
    private static func pastDate(_ value: Any?) -> Date? {
        guard let date = date(value), date <= Date().addingTimeInterval(futureTolerance) else { return nil }
        return date
    }
}
