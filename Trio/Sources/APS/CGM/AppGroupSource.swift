import Combine
import Foundation
import LoopKit
import LoopKitUI

public extension GlucoseTrend {
    var direction: String {
        switch self {
        case .upUpUp:
            return "DoubleUp"
        case .upUp:
            return "SingleUp"
        case .up:
            return "FortyFiveUp"
        case .flat:
            return "Flat"
        case .down:
            return "FortyFiveDown"
        case .downDown:
            return "SingleDown"
        case .downDownDown:
            return "DoubleDown"
        }
    }
}

struct AppGroupSource: GlucoseSource {
    var cgmManager: CGMManagerUI?
    var glucoseManager: FetchGlucoseManager?
    let from: String
    var cgmType: CGMType

    let cgmDisplayState = CurrentValueSubject<CgmDisplayState?, Never>(nil)
    let cgmProgressHighlight = CurrentValueSubject<LoopKit.DeviceLifecycleProgress?, Never>(nil)
    let xDrip4iOSCGMState = CurrentValueSubject<XDrip4iOSCGMState?, Never>(nil)

    func fetch(_ heartbeat: DispatchTimer?) -> AnyPublisher<[BloodGlucose], Never> {
        guard let suiteName = Bundle.main.appGroupSuiteName,
              let sharedDefaults = UserDefaults(suiteName: suiteName)
        else {
            xDrip4iOSCGMState.value = nil
            applyRichState(nil)
            return Just([]).eraseToAnyPublisher()
        }

        return Just(fetchLastBGs(60, sharedDefaults, heartbeat)).eraseToAnyPublisher()
    }

    func fetchIfNeeded() -> AnyPublisher<[BloodGlucose], Never> {
        fetch(nil)
    }

    private func fetchLastBGs(_ count: Int, _ sharedDefaults: UserDefaults, _ heartbeat: DispatchTimer?) -> [BloodGlucose] {
        let sharedData = sharedDefaults.data(forKey: "latestReadings")
        // Only check heartbeat when the readings key exists.
        if sharedData != nil {
            HeartBeatManager.shared.checkCGMBluetoothTransmitter(sharedUserDefaults: sharedDefaults, heartbeat: heartbeat)
        }
        debug(.cgm, "Reading glucose shared through the app group")

        let decoded = sharedData
            .flatMap { try? JSONSerialization.jsonObject(with: $0, options: []) }

        // Older producers may wrap readings in a dictionary.
        let sgvs: [AnyObject]
        if let dict = decoded as? [String: Any] {
            sgvs = (dict["recentReadings"] as? [AnyObject]) ?? []
        } else if let arr = decoded as? [AnyObject] {
            sgvs = arr
        } else {
            sgvs = []
        }

        xDrip4iOSCGMState.value = XDrip4iOSCGMMetadataDecoder.decode(
            sharedDefaults: sharedDefaults,
            readings: sgvs,
            source: from,
            parseDate: parseDate
        )
        if xDrip4iOSCGMState.value != nil {
            refreshCGMStatus()
        } else {
            applyRichState(decoded as? [String: Any])
        }

        var results: [BloodGlucose] = []

        for sgv in sgvs.prefix(count) {
            guard
                let glucose = sgv["Value"] as? Int,
                let timestamp = sgv["DT"] as? String,
                let date = parseDate(timestamp),
                let milliseconds = Int(exactly: (date.timeIntervalSince1970 * 1000).rounded(.towardZero))
            else { continue }

            var direction: String?

            // Dexcom changed the format of trend in 2021 so we accept both String/Int types
            if let directionString = sgv["direction"] as? String {
                direction = directionString
            } else if let intTrend = sgv["trend"] as? Int {
                direction = GlucoseTrend(rawValue: intTrend)?.direction
            } else if let intTrend = sgv["Trend"] as? Int {
                direction = GlucoseTrend(rawValue: intTrend)?.direction
            } else if let stringTrend = sgv["trend"] as? String, let intTrend = Int(stringTrend) {
                direction = GlucoseTrend(rawValue: intTrend)?.direction
            }

            guard let direction = direction else { continue }

            if let from = sgv["from"] as? String {
                guard from == self.from else { continue }
            }

            results.append(
                BloodGlucose(
                    sgv: glucose,
                    direction: BloodGlucose.Direction(rawValue: direction),
                    date: Decimal(milliseconds),
                    dateString: date,
                    unfiltered: Decimal(glucose),
                    filtered: nil,
                    noise: nil,
                    glucose: glucose,
                    type: "sgv"
                )
            )
        }
        return results
    }

    // Refresh Home status between glucose fetches.
    func refreshCGMStatus(at now: Date = Date()) {
        guard let information = xDrip4iOSCGMState.value else { return }
        cgmDisplayState.value = information.presentation(at: now)?.homeHighlight
        cgmProgressHighlight.value = information.lifecycleProgress(at: now)
    }

    /// Reads the rich top-level dict from xDrip4iOS (when present) and
    /// pushes status + lifecycle into the publishers HomeStateModel
    /// subscribes to. Defensive on every key — xDrip4iOS ships partial dicts
    /// during warmup / failure / between sensors.
    private func applyRichState(_ payload: [String: Any]?) {
        guard let payload else {
            cgmDisplayState.value = nil
            cgmProgressHighlight.value = nil
            return
        }

        let cgm = payload["cgm"] as? [String: Any]
        cgmDisplayState.value = parseStatus(cgm?["status"] as? [String: Any])
        cgmProgressHighlight.value = parseSensorLifecycle(cgm?["sensor"] as? [String: Any])
    }

    private func parseStatus(_ status: [String: Any]?) -> CgmDisplayState? {
        guard let status,
              let message = status["localizedMessage"] as? String,
              !message.isEmpty
        else { return nil }
        return CgmDisplayState(
            localizedMessage: message,
            imageName: (status["imageName"] as? String) ?? "",
            status: cgmDisplayStatus(forCode: status["displayState"] as? String ?? status["code"] as? String)
        )
    }

    /// xDrip4iOS sends a free-form code string (e.g. "normal", "warning",
    /// "critical", "warmup", "calibration_needed", "sensor_failed"). We
    /// fold anything unfamiliar into `.warning` so unknown future codes
    /// surface visibly instead of going silent.
    private func cgmDisplayStatus(forCode code: String?) -> CgmDisplayStatus {
        switch code?.lowercased() {
        case nil,
             "normal",
             "ok": return .normal
        case "critical",
             "expired",
             "sensor_failed",
             "session_failed",
             "stopped": return .critical
        default: return .warning
        }
    }

    private func parseSensorLifecycle(_ sensor: [String: Any]?) -> DeviceLifecycleProgress? {
        guard let sensor else { return nil }
        let percent = (sensor["percentComplete"] as? NSNumber)?.doubleValue
        guard let percent else { return nil }
        let progressState = lifecycleProgressState(
            for: sensor["progressState"] as? String,
            isInWarmup: sensor["isInWarmup"] as? Bool ?? false,
            isExpired: sensor["isExpired"] as? Bool ?? false
        )
        return AppGroupLifecycleProgress(
            percentComplete: max(0, min(1, percent)),
            progressState: progressState
        )
    }

    private func lifecycleProgressState(
        for code: String?,
        isInWarmup: Bool,
        isExpired: Bool
    ) -> DeviceLifecycleProgressState {
        if isExpired { return .critical }
        if isInWarmup { return .normalCGM }
        switch code?.lowercased() {
        case "critical": return .critical
        case "warning": return .warning
        default: return .normalCGM
        }
    }

    private func parseDate(_ timestamp: String) -> Date? {
        // timestamp looks like "/Date(1462404576000)/"
        guard let re = try? NSRegularExpression(pattern: "\\((.*)\\)"),
              let match = re.firstMatch(in: timestamp, range: NSRange(timestamp.startIndex..., in: timestamp)),
              let range = Range(match.range(at: 1), in: timestamp),
              let milliseconds = Double(timestamp[range]), milliseconds.isFinite
        else {
            return nil
        }

        return Date(timeIntervalSince1970: milliseconds / 1000)
    }

    func sourceInfo() -> [String: Any]? {
        [GlucoseSourceKey.description.rawValue: "Group ID: \(Bundle.main.appGroupSuiteName ?? String(localized: "Not set"))"]
    }
}

private struct AppGroupLifecycleProgress: DeviceLifecycleProgress {
    let percentComplete: Double
    let progressState: DeviceLifecycleProgressState
}

public extension Bundle {
    var appGroupSuiteName: String? {
        object(forInfoDictionaryKey: "AppGroupID") as? String
    }
}
