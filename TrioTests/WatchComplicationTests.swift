import Combine
import CoreData
import Foundation
import SwiftUI
import Swinject
import Testing
@testable import Trio
import WatchConnectivity

@Suite("Watch Complication") struct WatchComplicationTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeModel(_ kind: ComplicationKind, _ state: ComplicationState, at date: Date) -> ComplicationModel {
        ComplicationModel(kind: kind, state: state, rendering: ComplicationRendering(referenceDate: date))
    }

    private func decodeSettings(_ json: String) throws -> TrioSettings {
        try JSONDecoder().decode(TrioSettings.self, from: Data(json.utf8))
    }

    @Test("Settings without complication keys use the defaults") func settingsDefaults() throws {
        let settings = try decodeSettings("{}")
        #expect(settings.watchComplicationCornerValue == WatchComplicationDefaults.cornerValue)
        #expect(settings.watchComplicationSecondaryValue == WatchComplicationDefaults.secondaryValue)
        #expect(settings.watchComplicationStaleMinutes == WatchComplicationDefaults.staleMinutes)
        #expect(settings.watchComplicationColorMode == .color)
    }

    @Test("Stored complication settings decode") func settingsDecode() throws {
        let json = #"""
        {"watchComplicationCornerValue": "cob", "watchComplicationSecondaryValue": "loopAge",
         "watchComplicationStaleMinutes": 30, "watchComplicationColorMode": "monochrome"}
        """#
        let settings = try decodeSettings(json)
        #expect(settings.watchComplicationCornerValue == .cob)
        #expect(settings.watchComplicationSecondaryValue == .loopAge)
        #expect(settings.watchComplicationStaleMinutes == 30)
        #expect(settings.watchComplicationColorMode == .monochrome)
    }

    @Test("Settings without Bobble keys use the Bobble defaults") func bobbleSettingsDefaults() throws {
        let settings = try decodeSettings("{}")
        #expect(settings.watchComplicationBobbleShowsAge == WatchComplicationDefaults.bobbleShowsAge)
    }

    @Test("Stored Bobble settings decode") func bobbleSettingsDecode() throws {
        let json = #"""
        {"watchComplicationBobbleShowsAge": false}
        """#
        let settings = try decodeSettings(json)
        #expect(!settings.watchComplicationBobbleShowsAge)
    }

    @Test("Out-of-range stale minutes are clamped on decode") func staleMinutesClamped() throws {
        #expect(try decodeSettings(#"{"watchComplicationStaleMinutes": 0}"#).watchComplicationStaleMinutes == 10)
        #expect(try decodeSettings(#"{"watchComplicationStaleMinutes": 999}"#).watchComplicationStaleMinutes == 30)
        #expect(WatchComplicationDefaults.clampedStaleMinutes(-3) == 10)
        #expect(WatchComplicationDefaults.clampedStaleMinutes(30) == 30)
    }

    @Test("Mark Stale After steps from 15 to exactly 10 and 30 and its hint explains the stale face") func markStaleAfterJourney() {
        let range = WatchComplicationDefaults.staleMinutesRange
        let step = WatchComplicationDefaults.staleMinutesStep
        #expect(WatchComplicationDefaults.staleMinutes == 15)
        #expect(range == 10 ... 30)
        #expect(Array(stride(from: range.lowerBound, through: range.upperBound, by: step)) == [10, 15, 20, 25, 30])
        let hint = WatchConfigAppleWatchView.markStaleAfterHint
        #expect(hint.contains("the glucose shows -- with the reading's age"))
        #expect(hint.contains("Complications can fall behind the phone, sometimes by a lot"))
        #expect(hint.contains("The Contact Image updates with every reading"))
        #expect(!hint.contains("15 minutes"))
    }

    @Test("Renaming the stale setting keeps its stored key") func staleSettingKeyUnchanged() throws {
        var settings = try decodeSettings("{}")
        settings.watchComplicationStaleMinutes = 25
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any]
        #expect((encoded?["watchComplicationStaleMinutes"] as? NSNumber)?.intValue == 25)
        #expect(WatchMessageKeys.complicationStaleMinutes == "complicationStaleMinutes")
    }

    @Test("Clamping stays within 10 to 30 and is idempotent", arguments: -5 ... 40) func clampProperty(minutes: Int) {
        let clamped = WatchComplicationDefaults.clampedStaleMinutes(minutes)
        #expect(clamped == min(30, max(10, minutes)))
        #expect(WatchComplicationDefaults.clampedStaleMinutes(clamped) == clamped)
    }

    @Test("Snapshot round-trips through the store encoding") func snapshotRoundTrips() throws {
        let sample = ComplicationState.sample(
            units: "mg/dL",
            settings: ComplicationSlotSettings(cornerValue: .cob, secondaryValue: .loopAge, staleMinutes: 25),
            date: now
        )
        let data = try JSONEncoder().encode(sample)
        let decoded = try JSONDecoder().decode(ComplicationState.self, from: data)
        #expect(decoded == sample)
        #expect(!decoded.isMmol)
        #expect(decoded.history.count == 36)
        #expect(decoded.cornerValue == .cob)
        #expect(decoded.staleAfter == 25 * 60)
    }

    @Test("Units decide the gauge range and clamp the value") func gaugeRange() {
        var state = ComplicationState.sample(units: "mmol/L", date: now)
        #expect(abs(state.gaugeRange.lowerBound - 2.5) < 0.01)
        #expect(abs(state.gaugeRange.upperBound - 16.1) < 0.01)
        state.glucoseValue = 25
        #expect(state.gaugeValue == state.gaugeRange.upperBound)
        state.glucoseValue = 1
        #expect(state.gaugeValue == state.gaugeRange.lowerBound)

        state = ComplicationState.sample(units: "mg/dL", date: now)
        #expect(state.gaugeRange == 45 ... 290)
        #expect(state.gaugeValue == 115)
    }

    @Test("Staleness follows the configured minutes") func staleness() {
        var state = ComplicationState.sample(units: "mg/dL", settings: ComplicationSlotSettings(staleMinutes: 10), date: now)
        #expect(!state.isStale(at: now.addingTimeInterval(9 * 60)))
        #expect(state.isStale(at: now.addingTimeInterval(11 * 60)))
        #expect(state.minutesAgo(at: now.addingTimeInterval(11 * 60)) == 11)
        state.staleMinutes = WatchComplicationDefaults.staleMinutes
        #expect(!state.isStale(at: now.addingTimeInterval(14 * 60)))
        #expect(state.isStale(at: now.addingTimeInterval(16 * 60)))
    }

    @Test("Staleness flips just after the configured minutes") func stalenessThreshold() {
        let settings = ComplicationSlotSettings(staleMinutes: 10)
        let state = ComplicationState.sample(units: "mg/dL", settings: settings, date: now)
        #expect(!state.isStale(at: now.addingTimeInterval(10 * 60)))
        #expect(state.isStale(at: now.addingTimeInterval(10 * 60 + 1)))
    }

    @Test("A stale reading is greyed") func staleReadingGreyed() {
        let settings = ComplicationSlotSettings(staleMinutes: 10)
        let state = ComplicationState.sample(units: "mg/dL", settings: settings, date: now)
        let fresh = makeModel(.glucose, state, at: now.addingTimeInterval(7 * 60))
        #expect(fresh.valueColor == .primary)
        #expect(fresh.dimColor == .primary)
        let stale = makeModel(.glucose, state, at: now.addingTimeInterval(11 * 60))
        #expect(stale.glucoseColor == ComplicationModel.staleText)
        #expect(stale.valueColor == ComplicationModel.staleText)
        #expect(stale.dimColor == ComplicationModel.staleText)
    }

    @Test("Monochrome keeps the glucose text white and the ring and chart coloured") func monochromeText() {
        let stops = [
            ComplicationRingStop(location: 0, colorHex: "#E65C5C"),
            ComplicationRingStop(location: 1, colorHex: "#5CE65C")
        ]
        var state = ComplicationState.sample(units: "mg/dL", ringStops: stops, date: now)
        state.glucoseColorHex = "#E65C5C"
        let colored = makeModel(.gauge, state, at: now)
        #expect(colored.glucoseTextColor == state.glucoseColor)
        state.colorMode = .monochrome
        let monochrome = makeModel(.gauge, state, at: now)
        #expect(monochrome.glucoseTextColor == .primary)
        #expect(monochrome.glucoseColor == state.glucoseColor)
        #expect(monochrome.gaugeGradient == colored.gaugeGradient)
    }

    @Test("Snapshots saved before the colour mode decode as colour") func colorModeMissingDecodes() throws {
        var state = ComplicationState.sample(units: "mg/dL", date: now)
        state.colorMode = nil
        let decoded = try JSONDecoder().decode(ComplicationState.self, from: JSONEncoder().encode(state))
        #expect(!decoded.isMonochrome)
    }

    @Test("Colour mode travels to the watch in the payload") func colorModeInPayload() {
        var state = WatchState(date: now)
        state.complicationColorMode = .monochrome
        let payload = BaseWatchManager.watchStateToDictionary(from: state)
        #expect(payload[WatchMessageKeys.complicationColorMode] as? String == "monochrome")
    }

    @Test("Snapshots saved before the Bobble options decode as the defaults") func bobbleOptionsMissingDecode() throws {
        var state = ComplicationState.sample(units: "mg/dL", date: now)
        state.bobbleShowsAge = nil
        let decoded = try JSONDecoder().decode(ComplicationState.self, from: JSONEncoder().encode(state))
        #expect(decoded.bobbleShowsAge == nil)
        #expect(decoded.showsBobbleAge == WatchComplicationDefaults.bobbleShowsAge)
    }

    @Test("Bobble options travel to the watch in the payload") func bobbleOptionsInPayload() {
        var state = WatchState(date: now)
        state.complicationBobbleShowsAge = false
        let payload = BaseWatchManager.watchStateToDictionary(from: state)
        #expect(payload[WatchMessageKeys.complicationBobbleShowsAge] as? Bool == false)
    }

    @Test("A stale gauge replaces the glucose with dashes") func staleGauge() {
        let settings = ComplicationSlotSettings(staleMinutes: 10)
        let state = ComplicationState.sample(units: "mg/dL", settings: settings, date: now)
        let fresh = makeModel(.gauge, state, at: now.addingTimeInterval(10 * 60))
        #expect(fresh.glucoseText == "115")
        #expect(fresh.cornerMainText == "115")
        let stale = makeModel(.gauge, state, at: now.addingTimeInterval(10 * 60 + 1))
        #expect(stale.glucoseText == "--")
        #expect(stale.cornerMainText == "--")
    }

    @Test("Every kind hides a stale glucose") func staleGlucoseByKind() {
        var state = ComplicationState.sample(units: "mg/dL", date: now)
        state.trend = "Flat"
        let freshDate = now.addingTimeInterval(TimeInterval(state.staleMinutes * 60))
        let staleDate = now.addingTimeInterval(TimeInterval(state.staleMinutes * 60 + 1))
        #expect(makeModel(.glucose, state, at: freshDate).glucoseWithArrow == "115→")
        #expect(makeModel(.glucose, state, at: staleDate).glucoseWithArrow == "--")
        #expect(makeModel(.glucose, state, at: staleDate).cornerMainText == "--")
        #expect(makeModel(.chart, state, at: staleDate).glucoseText == "--")
        #expect(makeModel(.iob, state, at: staleDate).cornerMainText == "--")
    }

    @Test("Slot text follows the chosen value") func slotText() {
        var state = ComplicationState.sample(units: "mmol/L", date: now)
        state.trend = "FortyFiveUp"
        state.delta = "+0.3"
        #expect(state.trendArrow == "↗︎")
        #expect(state.labelledText(for: .nothing) == "")
        #expect(state.labelledText(for: .iob) == "IOB 1.25")
        #expect(state.plainText(for: .iob) == "1.25")
        #expect(state.labelledText(for: .cob) == "COB 12")
        #expect(state.labelledText(for: .delta) == "↗︎ +0.3")
        #expect(state.labelledText(for: .delta, withArrow: false) == "+0.3")
        #expect(state.plainText(for: .delta, withArrow: false) == "+0.3")
        #expect(state.labelledText(for: .loopAge) == "Loop 2 min")
        state.trend = "Unknown"
        #expect(state.trendArrow == "")
        #expect(state.plainText(for: .delta) == "+0.3")
    }

    @Test("Loop staleness is separate from reading staleness") func loopStaleness() {
        var state = ComplicationState.sample(units: "mmol/L", settings: ComplicationSlotSettings(staleMinutes: 15), date: now)
        state.loopDate = now.addingTimeInterval(-20 * 60)
        let model = makeModel(.iob, state, at: now)
        #expect(!model.isStale)
        #expect(model.isLoopStale)
        #expect(model.valueColor == ComplicationModel.staleText)
        #expect(model.statusLine == "loop 20 min")
        state.loopDate = nil
        #expect(!state.isLoopStale(at: now.addingTimeInterval(3600)))
    }

    @Test("Loop age counts up from the loop date") func loopAge() {
        var state = ComplicationState.sample(units: "mg/dL", date: now)
        state.loopDate = now
        state.lastLoopTime = "1 min"
        #expect(state.loopAgeText(at: now.addingTimeInterval(7 * 60)) == "7 min")
        #expect(state.loopAgeText(at: now.addingTimeInterval(-60)) == "0 min")
        #expect(state.loopAgeText(at: now.addingTimeInterval(1440 * 60)) == "1440 min")
        #expect(state.loopAgeText(at: now.addingTimeInterval(1441 * 60)) == "--")
        let model = makeModel(.glucose, state, at: now.addingTimeInterval(7 * 60))
        #expect(model.displayedState.labelledText(for: .loopAge) == "Loop 7 min")

        state.loopDate = nil
        #expect(state.loopAgeText(at: now.addingTimeInterval(7 * 60)) == "1 min")
    }

    @Test("A stale loop replaces IOB and COB with dashes") func loopStaleValues() {
        var state = ComplicationState.sample(units: "mg/dL", settings: ComplicationSlotSettings(staleMinutes: 15), date: now)
        state.loopDate = now.addingTimeInterval(-15 * 60)
        var model = makeModel(.iob, state, at: now)
        #expect(model.displayedState.iob == "1.25")
        #expect(model.iobText == "1.25 U")
        #expect(model.cobText == "12 g")
        #expect(model.valueColor == .primary)

        state.loopDate = now.addingTimeInterval(-16 * 60)
        model = makeModel(.iob, state, at: now)
        #expect(model.displayedState.iob == "--")
        #expect(model.displayedState.cob == "--")
        #expect(model.iobText == "--")
        #expect(model.cobText == "--")
        #expect(model.displayedState.labelledText(for: .iob) == "IOB --")
        #expect(model.displayedState.plainText(for: .cob) == "--")
        #expect(model.valueColor == ComplicationModel.staleText)
    }

    @Test("A missing loop date greys IOB and COB but keeps their values") func loopUnknown() {
        var state = ComplicationState.sample(units: "mg/dL", date: now)
        state.loopDate = nil
        let model = makeModel(.iob, state, at: now)
        #expect(model.isLoopUnknown)
        #expect(!model.isLoopStale)
        #expect(model.displayedState.iob == "1.25")
        #expect(model.iobText == "1.25 U")
        #expect(model.valueColor == ComplicationModel.staleText)
        let rendering = ComplicationRendering(referenceDate: now, isPlaceholder: true)
        #expect(!ComplicationModel(kind: .iob, state: .placeholder, rendering: rendering).isLoopUnknown)
    }

    @Test("Ring and chart band follow the user's limits") func inRangeBand() {
        var state = ComplicationState.sample(units: "mg/dL", date: now)
        #expect(state.inRangeBand == 70 ... 180)
        state.limits = 80 ... 160
        #expect(state.inRangeBand == 80 ... 160)
        state.limits = nil
        #expect(state.inRangeBand == 70 ... 180)
    }

    @Test("Without ring stops the gauge ring is one neutral colour") func ringFallback() throws {
        let state = ComplicationState.sample(units: "mg/dL", date: now)
        #expect(state.ringStops == nil)
        #expect(makeModel(.gauge, state, at: now).gaugeGradient == Gradient(colors: [.white, .white]))
        var stored = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any]
        stored?.removeValue(forKey: "ringStops")
        let legacy = try JSONSerialization.data(withJSONObject: stored ?? [:])
        let decoded = try JSONDecoder().decode(ComplicationState.self, from: legacy)
        #expect(decoded.ringStops == nil)
        #expect(makeModel(.gauge, decoded, at: now).gaugeGradient == Gradient(colors: [.white, .white]))
    }

    @Test("The gauge ring draws the stops the phone sent") func ringFollowsPhoneStops() {
        let stops = [
            ComplicationRingStop(location: 0, colorHex: "#E65C5C"),
            ComplicationRingStop(location: 0.5, colorHex: "#5CE65C"),
            ComplicationRingStop(location: 1, colorHex: "#A35CE6")
        ]
        let state = ComplicationState.sample(units: "mmol/L", ringStops: stops, date: now)
        let gradient = makeModel(.gauge, state, at: now).gaugeGradient
        #expect(gradient.stops.map(\.location) == [0, 0.5, 1])
        #expect(gradient.stops.map(\.color) == stops.compactMap { Color(complicationHex: $0.colorHex) })
        let tinted = ComplicationModel(
            kind: .gauge,
            state: state,
            rendering: ComplicationRendering(referenceDate: now, fullColor: false)
        )
        #expect(tinted.gaugeGradient == Gradient(colors: [ComplicationModel.staleText, ComplicationModel.staleText]))
        #expect(
            makeModel(.gauge, state, at: now.addingTimeInterval(16 * 60))
                .gaugeGradient == Gradient(colors: [ComplicationModel.staleText, ComplicationModel.staleText])
        )
    }

    @Test("Static ring stops are Trio's three bands with edges at the limits") func staticRingStops() {
        let stops = complicationRingStops(
            highGlucoseColorValue: 180,
            lowGlucoseColorValue: 70,
            targetGlucose: 100,
            glucoseColorScheme: .staticColor
        )
        let range = WatchComplicationDefaults.gaugeRangeMgdl
        let lowEdge = (70 - range.lowerBound) / (range.upperBound - range.lowerBound)
        let highEdge = (180 - range.lowerBound) / (range.upperBound - range.lowerBound)
        #expect(stops.map(\.location) == [0, lowEdge, lowEdge, highEdge, highEdge, 1])
        let low = Color.staticLow.toHexString()
        let inRange = Color.staticInRange.toHexString()
        let high = Color.staticHigh.toHexString()
        #expect(stops.map(\.colorHex) == [low, low, inRange, inRange, high, high])
    }

    @Test("Dynamic ring stops match the reading colour along the gauge") func dynamicRingStops() {
        let stops = complicationRingStops(
            highGlucoseColorValue: 220,
            lowGlucoseColorValue: 55,
            targetGlucose: 100,
            glucoseColorScheme: .dynamicColor
        )
        let range = WatchComplicationDefaults.gaugeRangeMgdl
        #expect(stops.count == 13)
        #expect(stops.first?.location == 0)
        #expect(stops.last?.location == 1)
        for stop in stops {
            let glucose = Decimal(range.lowerBound + stop.location * (range.upperBound - range.lowerBound))
            let expected = getDynamicGlucoseColor(
                glucoseValue: glucose,
                highGlucoseColorValue: 220,
                lowGlucoseColorValue: 55,
                targetGlucose: 100,
                glucoseColorScheme: .dynamicColor
            ).toHexString()
            #expect(stop.colorHex == expected)
        }
        #expect(stops.first?.colorHex == Color.dynamicRed.toHexString())
        #expect(stops.last?.colorHex == Color.dynamicPurple.toHexString())
    }

    @Test("Ring stops travel to the watch in the payload") func ringStopsInPayload() {
        var state = WatchState(date: now)
        state.complicationRingStops = [ComplicationRingStop(location: 0.25, colorHex: "#5CE65C")]
        let payload = BaseWatchManager.watchStateToDictionary(from: state)
        let sent = payload[WatchMessageKeys.complicationRingStops] as? [[String: Any]]
        #expect(sent?.compactMap(ComplicationRingStop.init(payload:)) == state.complicationRingStops)
    }

    @Test("One trend arrow per layout", arguments: [WatchComplicationValue.delta, .iob]) func oneArrowPerLayout(
        value: WatchComplicationValue
    ) {
        var state = ComplicationState.sample(
            units: "mg/dL",
            settings: ComplicationSlotSettings(cornerValue: value, secondaryValue: value),
            date: now
        )
        state.trend = "FortyFiveUp"
        state.delta = "+5"
        let arrow = state.trendArrow
        func arrows(_ text: String) -> Int { text.components(separatedBy: arrow).count - 1 }
        let glucose = makeModel(.glucose, state, at: now)
        let chart = makeModel(.chart, state, at: now)
        let gauge = makeModel(.gauge, state, at: now)
        #expect(arrows(chart.glucoseWithArrow + chart.secondaryTextBesideArrow) == 1)
        #expect(arrows(glucose.cornerMainText + glucose.cornerText) == 1)
        #expect(arrows(glucose.glucoseText + glucose.secondaryText) == (value == .delta ? 1 : 0))
        #expect(arrows(gauge.glucoseText + gauge.secondaryText) == (value == .delta ? 1 : 0))
        state.trend = "Unknown"
        let unknown = makeModel(.glucose, state, at: now)
        #expect(arrows(unknown.cornerMainText + unknown.cornerText) == 0)
    }

    @Test("Placeholder has no reading and a neutral colour") func placeholder() {
        let state = ComplicationState.placeholder
        #expect(state.gaugeValue == nil)
        let rendering = ComplicationRendering(referenceDate: now, isPlaceholder: true)
        let model = ComplicationModel(kind: .gauge, state: state, rendering: rendering)
        #expect(model.gaugeValue == (45.0 + 290.0) / 2)
        #expect(model.gaugeGradient == Gradient(colors: [ComplicationModel.staleText, ComplicationModel.staleText]))
        #expect(state.history.isEmpty)
        #expect(state.trendArrow == "")
        #expect(Color(complicationHex: "#4cd964") != nil)
        #expect(Color(complicationHex: "4cd964ff") == nil)
        #expect(Color(complicationHex: "zzz") == nil)
    }

    private func londonCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }

    private func londonDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) -> Date {
        londonCalendar().date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    @Test("Transfers are spread over what is left of the day") func transferBudgetSpread() {
        let noon = londonDate(2026, 6, 1, 12)
        let spread: TimeInterval = 12 * 60 * 60 / 6
        func isDue(after elapsed: TimeInterval) -> Bool {
            ComplicationTransferBudget.isTransferDue(
                at: noon,
                lastTransfer: noon.addingTimeInterval(-elapsed),
                remainingTransfers: 6,
                calendar: londonCalendar()
            )
        }
        #expect(!isDue(after: spread - 1))
        #expect(isDue(after: spread))
    }

    @Test("A scarce budget is never spent faster than the spread") func transferBudgetScarce() {
        let noon = londonDate(2026, 6, 1, 12)
        let isDueAfterTwoHours = ComplicationTransferBudget.isTransferDue(
            at: noon,
            lastTransfer: noon.addingTimeInterval(-2 * 60 * 60),
            remainingTransfers: 1,
            calendar: londonCalendar()
        )
        #expect(!isDueAfterTwoHours)
    }

    @Test("Transfers keep a minimum gap late in the day") func transferBudgetMinimumGap() {
        let lateEvening = londonDate(2026, 6, 1, 23)
        func isDue(after elapsed: TimeInterval) -> Bool {
            ComplicationTransferBudget.isTransferDue(
                at: lateEvening,
                lastTransfer: lateEvening.addingTimeInterval(-elapsed),
                remainingTransfers: 50,
                calendar: londonCalendar()
            )
        }
        #expect(!isDue(after: 10 * 60 - 1))
        #expect(isDue(after: 10 * 60))
    }

    @Test("An empty budget never transfers") func transferBudgetExhausted() {
        #expect(!ComplicationTransferBudget.isTransferDue(at: now, lastTransfer: .distantPast, remainingTransfers: 0))
    }

    @Test("The day's end follows the clock on a 25 hour day") func transferBudgetClockChange() {
        let lateOnClockChange = londonDate(2026, 10, 25, 23).addingTimeInterval(30 * 60)
        let isDueAfterTwentyMinutes = ComplicationTransferBudget.isTransferDue(
            at: lateOnClockChange,
            lastTransfer: lateOnClockChange.addingTimeInterval(-20 * 60),
            remainingTransfers: 1,
            calendar: londonCalendar()
        )
        #expect(!isDueAfterTwentyMinutes)
    }

    @Test("The application context payload is a property list") func applicationContextIsPropertyList() throws {
        var state = WatchState(date: now)
        state.currentGlucose = "115"
        state.lastLoopDate = now
        state.lowGlucoseLimit = 70
        state.highGlucoseLimit = 180
        state.maxBolus = 2.5
        state.forecastLines = ["iob": [100, 110]]
        state.forecastStartDate = now
        let context = [WatchMessageKeys.watchState: BaseWatchManager.watchStateToDictionary(from: state)]
        let data = try PropertyListSerialization.data(fromPropertyList: context, format: .binary, options: 0)
        #expect(!data.isEmpty)
    }

    @Test("Empty phone values become dashes") func emptyValuesBecomeDashes() {
        #expect(ComplicationState.presentOrMissing(nil) == "--")
        #expect(ComplicationState.presentOrMissing("") == "--")
        #expect(ComplicationState.presentOrMissing("1.25") == "1.25")
        var state = ComplicationState.sample(units: "mg/dL", date: now)
        state.iob = ComplicationState.presentOrMissing("")
        state.cob = ComplicationState.presentOrMissing("")
        let model = makeModel(.glucose, state, at: now)
        #expect(model.iobText == "--")
        #expect(model.cobText == "--")
        #expect(model.statusLine == "COB --")
        state.delta = ComplicationState.presentOrMissing("")
        #expect(state.labelledText(for: .delta) == "→ --")
        #expect(state.labelledText(for: .iob) == "IOB --")
        #expect(makeModel(.iob, state, at: now).cornerMainText == "--")
    }

    @Test("Stale data shows dashes in grey", arguments: ComplicationKind.allCases) func staleDataByKind(kind: ComplicationKind) {
        let state = ComplicationState.sample(units: "mg/dL", settings: ComplicationSlotSettings(staleMinutes: 10), date: now)
        let model = makeModel(kind, state, at: now.addingTimeInterval(10 * 60 + 1))
        #expect([model.glucoseText, model.iobText, model.cobText] == ["--", "--", "--"])
        #expect([model.glucoseColor, model.valueColor] == [ComplicationModel.staleText, ComplicationModel.staleText])
        #expect(model.gaugeGradient == Gradient(colors: [ComplicationModel.staleText, ComplicationModel.staleText]))
    }

    @Test("No app group without a resolved AppGroupID") func appGroupNeedsResolvedID() {
        #expect(ComplicationStore.appGroupID(from: nil) == nil)
        #expect(ComplicationStore.appGroupID(from: "") == nil)
        #expect(ComplicationStore.appGroupID(from: "$(APP_GROUP_ID)") == nil)
        #expect(ComplicationStore.appGroupID(from: "group.org.example.trio") == "group.org.example.trio")
    }

    @Test("Reloading clears its flag after reloading only installed data kinds") func complicationReloadClearsFlag() {
        var finishFetch: ([String]) -> Void = { _ in }
        var reloadedKinds: [String] = []
        let reloader = ComplicationReloader(fetchInstalledKinds: { finishFetch = $0 }) { reloadedKinds.append($0) }
        reloader.reload(["TrioGlucoseComplication", "TrioGaugeComplication"])
        #expect(reloader.isReloading)
        finishFetch(["TrioGlucoseComplication", "SomeOtherWidget"])
        #expect(!reloader.isReloading)
        #expect(reloadedKinds == ["TrioGlucoseComplication"])
        reloader.reload(["TrioGlucoseComplication"])
        #expect(reloader.isReloading)
        finishFetch([])
        #expect(!reloader.isReloading)
        #expect(reloadedKinds == ["TrioGlucoseComplication"])
    }

    @Test("Each threshold gets a timeline entry", arguments: [10, 15, 20, 25, 30]) func staleTransitionAtThreshold(minutes: Int) {
        var state = ComplicationState.sample(units: "mg/dL", settings: ComplicationSlotSettings(staleMinutes: minutes), date: now)
        state.loopDate = now.addingTimeInterval(-2 * 60)
        let threshold = TimeInterval(minutes * 60)
        let expected = [now.addingTimeInterval(threshold + 1), now.addingTimeInterval(threshold - 2 * 60 + 1)]
        #expect(state.staleTransitionDates(after: now, within: 2 * 60 * 60) == expected)
    }

    @Test("Timeline has an entry when the reading and the loop go stale") func staleTransitionDates() {
        let settings = ComplicationSlotSettings(staleMinutes: 15)
        var state = ComplicationState.sample(units: "mg/dL", settings: settings, date: now)
        state.loopDate = now.addingTimeInterval(-2 * 60)
        let dates = state.staleTransitionDates(after: now, within: 2 * 60 * 60)
        #expect(dates.contains(now.addingTimeInterval(15 * 60 + 1)))
        #expect(dates.contains(now.addingTimeInterval(13 * 60 + 1)))
        #expect(state.staleTransitionDates(after: now.addingTimeInterval(20 * 60), within: 2 * 60 * 60).isEmpty)
        state.loopDate = nil
        #expect(state.staleTransitionDates(after: now, within: 2 * 60 * 60).count == 1)
    }

    @Test("The loop turns from green to yellow to red") func loopFreshness() {
        var state = ComplicationState.sample(units: "mg/dL", date: now)
        state.loopDate = now
        #expect(makeModel(.loop, state, at: now.addingTimeInterval(5 * 60 + 30)).loopColor == ComplicationModel.loopGreen)
        #expect(makeModel(.loop, state, at: now.addingTimeInterval(5 * 60 + 31)).loopColor == ComplicationModel.loopYellow)
        let overdue = makeModel(.loop, state, at: now.addingTimeInterval(10 * 60 + 31))
        #expect(overdue.loopColor == ComplicationModel.loopRed)
        #expect(overdue.loopSymbol == "iphone.slash")
        state.loopDate = nil
        let unknown = makeModel(.loop, state, at: now)
        #expect(unknown.loopColor == ComplicationModel.staleText)
        #expect(unknown.loopSymbol == "iphone")
        #expect(unknown.loopTimeText == "--")
    }

    @Test("Timeline has an entry when the loop turns yellow and red") func loopFreshnessTransitionDates() {
        var state = ComplicationState.sample(units: "mg/dL", date: now)
        state.loopDate = now.addingTimeInterval(-2 * 60)
        let dates = state.loopFreshnessTransitionDates(after: now, within: 2 * 60 * 60)
        #expect(dates == [now.addingTimeInterval(3 * 60 + 31), now.addingTimeInterval(8 * 60 + 31)])
        state.loopDate = nil
        #expect(state.loopFreshnessTransitionDates(after: now, within: 2 * 60 * 60).isEmpty)
    }

    @Test("The last loop's time hides once it is a day old") func loopTimeHidesAfterADay() {
        var state = ComplicationState.sample(units: "mg/dL", date: now)
        state.loopDate = now
        #expect(makeModel(.loop, state, at: now.addingTimeInterval(60)).loopTimeText != "--")
        #expect(makeModel(.loop, state, at: now.addingTimeInterval(24 * 60 * 60 + 1)).loopTimeText == "--")
    }

    private func bobbleState(
        secondaryValue: WatchComplicationValue = .delta,
        trend: String = "Flat",
        hex: String = "#ff0000",
        delta: String = "+3",
        glucose: String? = nil,
        glucoseValue: Double? = nil,
        units: String = "mg/dL"
    ) -> ComplicationState {
        var state = ComplicationState.sample(
            units: units,
            settings: ComplicationSlotSettings(secondaryValue: secondaryValue, staleMinutes: 15),
            date: now
        )
        state.trend = trend
        state.delta = delta
        if let glucose { state.glucose = glucose }
        if let glucoseValue { state.glucoseValue = glucoseValue }
        state.glucoseColorHex = hex
        return state
    }

    private func placeholderModel(_ kind: ComplicationKind, _ state: ComplicationState) -> ComplicationModel {
        ComplicationModel(kind: kind, state: state, rendering: ComplicationRendering(referenceDate: now, isPlaceholder: true))
    }

    @Test("The Bobble hides a stale glucose") func bobbleStale() {
        let state = bobbleState(trend: "SingleUp")
        let fresh = makeModel(.glucoseBobble, state, at: now)
        #expect(fresh.glucoseText == "115")
        let stale = makeModel(.glucoseBobble, state, at: now.addingTimeInterval(15 * 60 + 1))
        #expect(stale.glucoseText == "--")
        #expect(stale.bobbleTrendRotation == nil)
        #expect(stale.bobbleDeltaText == nil)
        #expect(stale.bobbleValueColor == ComplicationModel.staleText)
    }

    @Test("The Bobble age is floored to whole minutes, hours and days") func bobbleAgeBoundaries() {
        func age(_ seconds: TimeInterval) -> String {
            ComplicationModel.bobbleAge(from: now, at: now.addingTimeInterval(seconds))
        }
        #expect(age(0) == "<1m")
        #expect(age(59) == "<1m")
        #expect(age(60) == "1m")
        #expect(age(59 * 60) == "59m")
        #expect(age(60 * 60) == "1h")
        #expect(age(3 * 3600 + 59 * 60) == "3h")
        #expect(age(24 * 3600) == "1d")
        #expect(age(48 * 3600) == "2d")
        #expect(age(-300) == "<1m")
        #expect(age(90 * 60) == "1h")
        #expect(age(25 * 3600) == "1d")
    }

    @Test("The Bobble age shows unless it is a placeholder or switched off") func bobbleAgeText() {
        var state = bobbleState()
        #expect(makeModel(.glucoseBobble, state, at: now.addingTimeInterval(5 * 60)).bobbleAgeText == "5m")
        #expect(placeholderModel(.glucoseBobble, state).bobbleAgeText == nil)
        state.bobbleShowsAge = false
        #expect(makeModel(.glucoseBobble, state, at: now).bobbleAgeText == nil)
    }

    @Test("The Bobble delta follows Small Line") func bobbleDeltaText() {
        var state = bobbleState()
        #expect(makeModel(.glucoseBobble, state, at: now).bobbleDeltaText == "+3")
        #expect(makeModel(.glucoseBobble, state, at: now.addingTimeInterval(15 * 60 + 1)).bobbleDeltaText == nil)
        #expect(makeModel(.glucoseBobble, bobbleState(secondaryValue: .iob), at: now).bobbleDeltaText == nil)
        state.delta = ComplicationState.missingValue
        #expect(makeModel(.glucoseBobble, state, at: now).bobbleDeltaText == nil)
        state.delta = ""
        #expect(makeModel(.glucoseBobble, state, at: now).bobbleDeltaText == nil)
    }

    @Test("The Bobble colours follow the colour mode and staleness") func bobbleColors() {
        var state = bobbleState()
        let colored = makeModel(.glucoseBobble, state, at: now)
        #expect(colored.bobbleValueColor == Color(complicationHex: state.glucoseColorHex))

        state.colorMode = .monochrome
        let monochrome = makeModel(.glucoseBobble, state, at: now)
        #expect(monochrome.bobbleValueColor == .white)

        state.colorMode = nil
        let tinted = ComplicationModel(
            kind: .glucoseBobble,
            state: state,
            rendering: ComplicationRendering(referenceDate: now, fullColor: false)
        )
        #expect(tinted.bobbleValueColor == .white)

        let stale = makeModel(.glucoseBobble, state, at: now.addingTimeInterval(15 * 60 + 1))
        #expect(stale.bobbleValueColor == ComplicationModel.staleText)
        #expect(placeholderModel(.glucoseBobble, state).bobbleValueColor == ComplicationModel.staleText)
    }

    @Test("The Bobble draws no system background") func bobbleBackground() {
        let state = bobbleState()
        #expect(!makeModel(.glucoseBobble, state, at: now).showsAccessoryBackground)
        #expect(!makeModel(.gauge, state, at: now).showsAccessoryBackground)
        #expect(makeModel(.glucose, state, at: now).showsAccessoryBackground)
    }

    @Test("The Bobble arrow points along the trend") func bobbleTrendRotation() {
        func model(_ trend: String) -> ComplicationModel {
            makeModel(.glucoseBobble, bobbleState(trend: trend), at: now)
        }
        #expect(model("SingleUp").bobbleTrendRotation == -90)
        #expect(model("FortyFiveUp").bobbleTrendRotation == -45)
        #expect(model("Flat").bobbleTrendRotation == 0)
        #expect(model("FortyFiveDown").bobbleTrendRotation == 45)
        #expect(model("DoubleDown").bobbleTrendRotation == 90)
        #expect(model("").bobbleTrendRotation == nil)
        #expect(model("NOT COMPUTABLE").bobbleTrendRotation == nil)
    }

    @Test("The shared rotation covers every trend") func sharedTrendRotation() {
        let expected: [BloodGlucose.Direction: Double?] = [
            .tripleUp: -90,
            .doubleUp: -90,
            .singleUp: -90,
            .fortyFiveUp: -45,
            .flat: 0,
            .fortyFiveDown: 45,
            .singleDown: 90,
            .doubleDown: 90,
            .tripleDown: 90,
            .none: nil,
            .notComputable: nil,
            .rateOutOfRange: nil
        ]
        for (direction, degrees) in expected {
            #expect(GlucoseTrendTriangle.rotationDegrees(forTrend: direction.rawValue) == degrees)
        }
        #expect(GlucoseTrendTriangle.rotationDegrees(forTrend: nil) == nil)
    }

    @Test("Bobble draws two arrows for a double and three for a triple trend") func bobbleArrowCount() {
        func model(_ trend: String) -> ComplicationModel {
            makeModel(.glucoseBobble, bobbleState(trend: trend), at: now)
        }
        #expect(model("Flat").bobbleTrendArrowCount == 1)
        #expect(model("SingleUp").bobbleTrendArrowCount == 1)
        #expect(model("FortyFiveDown").bobbleTrendArrowCount == 1)
        #expect(model("DoubleUp").bobbleTrendArrowCount == 2)
        #expect(model("DoubleDown").bobbleTrendArrowCount == 2)
        #expect(model("TripleUp").bobbleTrendArrowCount == 3)
        #expect(model("TripleDown").bobbleTrendArrowCount == 3)
    }

    @Test("The Bobble speaks the trend only when it draws the arrow") func bobbleTrendDescription() {
        func model(_ trend: String) -> ComplicationModel {
            makeModel(.glucoseBobble, bobbleState(trend: trend), at: now)
        }
        #expect(model("TripleUp").bobbleTrendDescription == "rising quickly")
        #expect(model("DoubleUp").bobbleTrendDescription == "rising quickly")
        #expect(model("SingleUp").bobbleTrendDescription == "rising")
        #expect(model("FortyFiveUp").bobbleTrendDescription == "rising slowly")
        #expect(model("Flat").bobbleTrendDescription == "steady")
        #expect(model("FortyFiveDown").bobbleTrendDescription == "falling slowly")
        #expect(model("SingleDown").bobbleTrendDescription == "falling")
        #expect(model("DoubleDown").bobbleTrendDescription == "falling quickly")
        #expect(model("TripleDown").bobbleTrendDescription == "falling quickly")
        #expect(model("").bobbleTrendDescription == nil)
        #expect(model("NOT COMPUTABLE").bobbleTrendDescription == nil)

        let stale = makeModel(.glucoseBobble, bobbleState(trend: "SingleDown"), at: now.addingTimeInterval(15 * 60 + 1))
        #expect(stale.bobbleTrendDescription == nil)
        #expect(placeholderModel(.glucoseBobble, bobbleState(trend: "SingleDown")).bobbleTrendDescription == nil)
    }

    @Test("The Bobble speaks the HUD's sentence") func bobbleAccessibilityText() {
        let later = now.addingTimeInterval(60)
        func spoken(_ state: ComplicationState, at date: Date? = nil) -> String {
            makeModel(.glucoseBobble, state, at: date ?? later).bobbleAccessibilityText
        }
        let inRange = bobbleState(trend: "SingleDown", delta: "-2", glucose: "120", glucoseValue: 120)
        #expect(spoken(inRange) == "Glucose 120 mg/dL, in range, falling, delta -2, 1 minute ago")
        #expect(
            spoken(bobbleState(trend: "SingleDown", delta: "-2", glucose: "60", glucoseValue: 60))
                == "Glucose 60 mg/dL, below range, falling, delta -2, 1 minute ago"
        )
        #expect(
            spoken(bobbleState(trend: "SingleDown", delta: "-2", glucose: "200", glucoseValue: 200))
                == "Glucose 200 mg/dL, above range, falling, delta -2, 1 minute ago"
        )
        #expect(
            spoken(bobbleState(trend: "Flat", delta: "+0", glucose: "400", glucoseValue: 400))
                == "Glucose high mg/dL, above range, steady, delta +0, 1 minute ago"
        )
        #expect(
            spoken(bobbleState(trend: "Flat", delta: "+0.0", glucose: "22.2", glucoseValue: 22.2, units: "mmol/L"))
                == "Glucose high mmol/L, above range, steady, delta +0.0, 1 minute ago"
        )
        #expect(
            spoken(bobbleState(trend: "SingleDown", delta: "--", glucose: "120", glucoseValue: 120))
                == "Glucose 120 mg/dL, in range, falling, 1 minute ago"
        )
        #expect(
            spoken(bobbleState(secondaryValue: .iob, trend: "SingleDown", delta: "-2", glucose: "120", glucoseValue: 120))
                == "Glucose 120 mg/dL, in range, falling, delta -2, 1 minute ago"
        )
        #expect(spoken(inRange, at: now.addingTimeInterval(16 * 60)) == "Glucose unavailable, 16 minutes ago")
        #expect(
            spoken(bobbleState(trend: "Flat", delta: "+0", glucose: "399", glucoseValue: 399))
                == "Glucose 399 mg/dL, above range, steady, delta +0, 1 minute ago"
        )
        #expect(
            spoken(bobbleState(trend: "Flat", delta: "+0", glucose: "401", glucoseValue: 401))
                == "Glucose 401 mg/dL, above range, steady, delta +0, 1 minute ago"
        )
        #expect(
            spoken(bobbleState(trend: "Flat", delta: "+0.0", glucose: "22.1", glucoseValue: 22.1, units: "mmol/L"))
                == "Glucose 22.1 mmol/L, above range, steady, delta +0.0, 1 minute ago"
        )
        #expect(
            spoken(bobbleState(trend: "Flat", delta: "+0.0", glucose: "22.3", glucoseValue: 22.3, units: "mmol/L"))
                == "Glucose 22.3 mmol/L, above range, steady, delta +0.0, 1 minute ago"
        )
        #expect(placeholderModel(.glucoseBobble, inRange).bobbleAccessibilityText == "No glucose data")
    }

    @Test("The Bobble speaks the reading age like the HUD") func bobbleSpokenAge() {
        #expect(ComplicationModel.bobbleSpokenAge(from: now, at: now.addingTimeInterval(30)) == "less than a minute ago")
        #expect(ComplicationModel.bobbleSpokenAge(from: now, at: now.addingTimeInterval(90)) == "1 minute ago")
        #expect(ComplicationModel.bobbleSpokenAge(from: now, at: now.addingTimeInterval(119 * 60)) == "1 hour, 59 minutes ago")
        #expect(ComplicationModel.bobbleSpokenAge(from: now, at: now.addingTimeInterval(-5 * 60)) == "less than a minute ago")
        #expect(ComplicationModel.bobbleSpokenAge(from: now, at: now.addingTimeInterval(60)) == "1 minute ago")
        #expect(ComplicationModel.bobbleSpokenAge(from: now, at: now.addingTimeInterval(25 * 3600)) == "1 day, 1 hour ago")
    }

    @Test("The Bobble is circular only and comes last") func bobbleKind() {
        #expect(ComplicationKind.glucoseBobble.slots == [.circular])
        #expect(ComplicationKind.allCases.last == .glucoseBobble)
        #expect(ComplicationKind.glucoseBobble.widgetKind == "TrioGlucoseBobbleComplication")
    }

    @Test("The Bobble gets a timeline date at each minute of the reading's first hour") func bobbleAgeTransitionDates() {
        var state = ComplicationState.sample(units: "mg/dL", date: now.addingTimeInterval(-90))
        let span: TimeInterval = 2 * 60 * 60
        let dates = state.bobbleAgeTransitionDates(after: now, within: span)
        #expect(dates == (2 ... 60).map { state.date.addingTimeInterval(TimeInterval($0 * 60)) })
        for date in dates {
            let before = ComplicationModel.bobbleAge(from: state.date, at: date.addingTimeInterval(-1))
            #expect(ComplicationModel.bobbleAge(from: state.date, at: date) != before)
        }

        #expect(state.bobbleAgeTransitionDates(after: now, within: 10 * 60).count == 10)

        state.date = now.addingTimeInterval(-2 * 60 * 60)
        #expect(state.bobbleAgeTransitionDates(after: now, within: span).isEmpty)

        state.date = now.addingTimeInterval(-90)
        state.bobbleShowsAge = false
        #expect(state.bobbleAgeTransitionDates(after: now, within: span).isEmpty)
    }
}

@MainActor @Suite("Closed watch delivery", .serialized) struct ClosedWatchDeliveryTests {
    private let transport = FakeWatchTransport()
    private let entityChanges = PassthroughSubject<Set<NSManagedObjectID>, Never>()
    private let context: NSManagedObjectContext
    private let manager: BaseWatchManager

    init() async throws {
        context = try await CoreDataStack.createForTests().newTaskContext()
        let resolver = Assembler([
            StorageAssembly(), ServiceAssembly(), APSAssembly(), NetworkAssembly(), UIAssembly(), SecurityAssembly(),
            TestAssembly(testContext: context)
        ]).resolver
        manager = BaseWatchManager(
            resolver: resolver,
            entityChanges: entityChanges.eraseToAnyPublisher()
        )
        manager.session = transport
        try await transport.discardStartupDeliveries(quietFor: 0.6)
    }

    private func entityChange(_ entityName: String) -> Set<NSManagedObjectID> {
        context.performAndWait { [NSEntityDescription.insertNewObject(forEntityName: entityName, into: context).objectID] }
    }

    @Test("With the watch app closed each phone change reaches the watch") func eachChangeReachesClosedWatch() async throws {
        manager.settingsDidChange(TrioSettings())
        try await transport.waitForApplicationContexts(1)
        manager.pumpSettingsDidChange(PumpSettings(insulinActionCurve: 10, maxBolus: 10, maxBasal: 2))
        try await transport.waitForApplicationContexts(2)
        manager.snoozeDidChange(Date())
        try await transport.waitForApplicationContexts(3)
        entityChanges.send(entityChange("OverrideStored"))
        try await transport.waitForApplicationContexts(4)
        entityChanges.send(entityChange("TempTargetStored"))
        try await transport.waitForApplicationContexts(5)
        entityChanges.send(entityChange("GlucoseStored"))
        try await transport.waitForApplicationContexts(6)
        #expect(transport.applicationContexts.map(\.keys.first) == [String?](repeating: WatchMessageKeys.watchState, count: 6))
        #expect(transport.messages.isEmpty)
    }
}

private final class FakeWatchTransport: WatchStateTransport {
    let isPaired = true
    let isWatchAppInstalled = true
    let isReachable = false
    let isComplicationEnabled = false
    let activationState = WCSessionActivationState.activated
    let remainingComplicationUserInfoTransfers = 0
    let outstandingUserInfoTransfers: [WCSessionUserInfoTransfer] = []
    private let lock = NSLock()
    private var recordedContexts: [[String: Any]] = []
    private var recordedMessages: [[String: Any]] = []

    var applicationContexts: [[String: Any]] { lock.withLock { recordedContexts } }
    var messages: [[String: Any]] { lock.withLock { recordedMessages } }

    func activate() {}

    func sendMessage(_ message: [String: Any], replyHandler _: (([String: Any]) -> Void)?, errorHandler _: ((Error) -> Void)?) {
        lock.withLock { recordedMessages.append(message) }
    }

    func updateApplicationContext(_ applicationContext: [String: Any]) throws {
        lock.withLock { recordedContexts.append(applicationContext) }
    }

    func transferUserInfo(_: [String: Any]) -> WCSessionUserInfoTransfer { WCSessionUserInfoTransfer() }

    func transferCurrentComplicationUserInfo(_: [String: Any]) -> WCSessionUserInfoTransfer { WCSessionUserInfoTransfer() }

    func waitForApplicationContexts(_ count: Int, within timeout: TimeInterval = 10) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while applicationContexts.count < count, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func discardStartupDeliveries(quietFor interval: TimeInterval) async throws {
        var deliveredBefore = -1
        while deliveredBefore != applicationContexts.count {
            deliveredBefore = applicationContexts.count
            try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        }
        lock.withLock { recordedContexts = [] }
    }
}
