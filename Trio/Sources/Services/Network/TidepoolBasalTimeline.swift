import Foundation
import LoopKit

/// Builds the basal and site change records Tidepool needs beyond the pump's own dose rows.
/// Pure functions, so the rules are testable without a Tidepool session.
enum TidepoolBasalTimeline {
    /// A temp basal as the insulin the pump delivered; `rate` is only the fallback without a pump report.
    ///
    /// `value` must be delivered units. Tidepool totals basal as rate x duration and ignores
    /// `deliveredUnits`, so the programmed rate would count insulin a pod never delivered.
    static func tempBasalDose(
        id: String,
        start: Date,
        end: Date,
        rate: Decimal,
        deliveredUnits: Decimal?,
        insulinType: InsulinType?,
        profile: [BasalProfileEntry]
    ) -> DoseEntry {
        let hours = max(0, end.timeIntervalSince(start)) / 3600
        let delivered = deliveredUnits.map { Double($0) } ?? Double(rate) * hours
        return DoseEntry(
            type: .tempBasal,
            startDate: start,
            endDate: max(start, end),
            value: delivered,
            unit: .units,
            decisionId: nil,
            deliveredUnits: delivered,
            syncIdentifier: id,
            scheduledBasalRate: ScheduledBasalInference.scheduledRate(at: start, in: profile).map(quantity),
            insulinType: insulinType,
            automatic: true,
            manuallyEntered: false,
            isMutable: false
        )
    }

    /// Scheduled basal and suspensions that ran between temp basals, oldest first.
    ///
    /// - Parameters:
    ///   - uploadedUntil: end of the last span already uploaded; nothing before it is repeated.
    ///   - knownUntil: time of the latest event the pump reported. Later spans can still change, so
    ///     they wait for the next upload.
    static func gapDoses(
        events: [ScheduledBasalInference.TimelineEvent],
        profile: [BasalProfileEntry],
        uploadedUntil: Date?,
        knownUntil: Date,
        insulinType: InsulinType?
    ) -> [DoseEntry] {
        let scheduled = ScheduledBasalInference.segments(events: events, profile: profile, now: knownUntil)
            .map { (type: DoseType.basal, start: $0.start, end: $0.end, rate: $0.rate) }

        let suspended = closedSuspensions(in: events)
            .map { (type: DoseType.suspend, start: $0.start, end: $0.end, rate: Decimal(0)) }

        return (scheduled + suspended)
            .sorted { $0.start < $1.start }
            .compactMap { span in
                let start = max(span.start, uploadedUntil ?? .distantPast)
                guard span.end > start, span.end <= knownUntil else { return nil }

                let isSuspend = span.type == .suspend
                let scheduledRate = isSuspend
                    ? ScheduledBasalInference.scheduledRate(at: start, in: profile)
                    : span.rate
                let name = isSuspend ? "Suspend" : "BasalRateSchedule"
                return DoseEntry(
                    type: span.type,
                    startDate: start,
                    endDate: span.end,
                    value: Double(span.rate),
                    unit: isSuspend ? .units : .unitsPerHour,
                    decisionId: nil,
                    // stable across retries, so Tidepool replaces instead of duplicating
                    syncIdentifier: "\(name) \(start.ISO8601Format())",
                    scheduledBasalRate: scheduledRate.map(quantity),
                    insulinType: insulinType,
                    // left open: `TidepoolService` fills it in from `automationHistory`
                    automatic: nil,
                    isMutable: false
                )
            }
    }

    /// Site and reservoir changes as events `TidepoolService` can upload.
    ///
    /// Tidepool shows a Trio site change from a tubing prime, which is what `.prime` becomes.
    /// Some pumps report a prime and a site change for the same moment; that is one site change.
    static func siteChangeEvents(from events: [PumpHistoryEvent]) -> [PersistedPumpEvent] {
        var primedAt = Set<Date>()
        return events
            .sorted { ($0.timestamp, $0.id) < ($1.timestamp, $1.id) }
            .compactMap { event in
                let type: PumpEventType
                switch event.type {
                case .nsSiteChange,
                     .prime:
                    guard primedAt.insert(event.timestamp).inserted else { return nil }
                    type = .prime
                case .rewind:
                    type = .rewind
                default:
                    return nil
                }
                return PersistedPumpEvent(
                    date: event.timestamp,
                    persistedDate: event.timestamp,
                    dose: nil,
                    isUploaded: true,
                    objectIDURL: URL(string: "x-coredata:///PumpEvent/\(event.id)")!,
                    raw: event.id.data(using: .utf8),
                    title: event.note,
                    type: type
                )
            }
    }

    /// Suspensions with a known resume; an open one is uploaded once delivery resumes.
    private static func closedSuspensions(
        in events: [ScheduledBasalInference.TimelineEvent]
    ) -> [(start: Date, end: Date)] {
        var spans: [(start: Date, end: Date)] = []
        var suspendedSince: Date?
        for event in events.sorted(by: { $0.start < $1.start }) {
            switch event.kind {
            case .suspend:
                suspendedSince = suspendedSince ?? event.start
            case .resume:
                if let start = suspendedSince { spans.append((start: start, end: event.start)) }
                suspendedSince = nil
            default:
                break
            }
        }
        return spans
    }

    private static func quantity(_ rate: Decimal) -> LoopQuantity {
        LoopQuantity(unit: .internationalUnitsPerHour, doubleValue: Double(rate))
    }
}
