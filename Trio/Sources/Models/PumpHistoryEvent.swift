import Foundation

struct PumpHistoryEvent: JSON, Equatable, Identifiable {
    let id: String
    let type: EventType
    let timestamp: Date
    let amount: Decimal?
    let duration: Int?
    let durationMin: Int?
    let rate: Decimal?
    let temp: TempType?
    let carbInput: Int?
    let fatInput: Int?
    let proteinInput: Int?
    let note: String?
    let isSMB: Bool?
    let isExternal: Bool?
    let isExternalInsulin: Bool?
    let isScheduledBasal: Bool?
    let deliveredUnits: Decimal?
    let programmedAmount: Decimal?
    let insulinType: String?
    /// Dose-time snapshot of the insulin model: peak in minutes, action duration in hours
    let peakTime: Decimal?
    let actionDuration: Decimal?

    init(
        id: String,
        type: EventType,
        timestamp: Date,
        amount: Decimal? = nil,
        duration: Int? = nil,
        durationMin: Int? = nil,
        rate: Decimal? = nil,
        temp: TempType? = nil,
        carbInput: Int? = nil,
        fatInput: Int? = nil,
        proteinInput: Int? = nil,
        note: String? = nil,
        isSMB: Bool? = nil,
        isExternal: Bool? = nil,
        isExternalInsulin: Bool? = nil,
        isScheduledBasal: Bool? = nil,
        deliveredUnits: Decimal? = nil,
        programmedAmount: Decimal? = nil,
        insulinType: String? = nil,
        peakTime: Decimal? = nil,
        actionDuration: Decimal? = nil
    ) {
        self.id = id
        self.type = type
        self.timestamp = timestamp
        self.amount = amount
        self.duration = duration
        self.durationMin = durationMin
        self.rate = rate
        self.temp = temp
        self.carbInput = carbInput
        self.fatInput = fatInput
        self.proteinInput = proteinInput
        self.note = note
        self.isSMB = isSMB
        self.isExternal = isExternal
        self.isExternalInsulin = isExternalInsulin
        self.isScheduledBasal = isScheduledBasal
        self.deliveredUnits = deliveredUnits
        self.programmedAmount = programmedAmount
        self.insulinType = insulinType
        self.peakTime = peakTime
        self.actionDuration = actionDuration
    }
}

enum EventType: String, JSON {
    case bolus = "Bolus"
    case smb = "SMB"
    case isExternal = "External Insulin"
    case tempBasal = "TempBasal"
    case tempBasalDuration = "TempBasalDuration"
    case pumpSuspend = "PumpSuspend"
    case pumpResume = "PumpResume"
    case pumpAlarm = "PumpAlarm"
    case pumpBattery = "PumpBattery"
    case rewind = "Rewind"
    case prime = "Prime"

    case nsTempBasal = "Temp Basal"
    case nsCarbCorrection = "Carb Correction"
    case nsTempTarget = "Temporary Target"
    case nsInsulinChange = "Insulin Change"
    case nsSiteChange = "Site Change"
    case nsBatteryChange = "Pump Battery Change"
    case nsAnnouncement = "Announcement"
    case nsSensorChange = "Sensor Start"
    case capillaryGlucose = "BG Check"
    case note = "Note"
}

enum TempType: String, JSON {
    case absolute
    case percent
}

extension PumpHistoryEvent {
    private enum CodingKeys: String, CodingKey {
        case id
        case type = "_type"
        case timestamp
        case amount
        case duration
        case durationMin = "duration (min)"
        case rate
        case temp
        case carbInput = "carb_input"
        case fatInput
        case proteinInput
        case note
        case isSMB
        case isExternal
        case isExternalInsulin
        case isScheduledBasal
        case deliveredUnits
        case programmedAmount
        case insulinType
        case peakTime
        case actionDuration
    }
}
