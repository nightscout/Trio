import LoopKit
import LoopKitUI
import SwiftUI

struct XDrip4iOSSettingsView: View {
    @Environment(\.guidanceColors) private var guidanceColors
    @AppStorage(UserDefaults.BTKey.cgmTransmitterDeviceAddress.rawValue) private var heartbeatAddress: String?
    @ObservedObject var state: CGMSettings.StateModel

    let cgmCurrent: CGMModel
    let openApp: (URL) -> Void

    @State private var shouldDisplayCGMAddress = false

    var body: some View {
        Group {
            headerSection
            configurationSection

            if let information = state.xDrip4iOSCGMState {
                sensorSection(information)
                readingsSection(information)

                if let producer = information.producer, hasProducerIdentity {
                    aboutSection(producer)
                }
            }
        }
        .alert("CGM Address", isPresented: $shouldDisplayCGMAddress) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(heartbeatAddress ?? "")
        }
    }

    private var headerSection: some View {
        // Adapted from AccuChekKit's settings header.
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Section {
                VStack(spacing: 0) {
                    bridgeHeader
                        .frame(height: 150)

                    if let sensor = state.xDrip4iOSCGMState?.sensor {
                        lifecycleBar(sensor, at: context.date)
                    }
                }

                if let information = state.xDrip4iOSCGMState,
                   let status = information.presentation(at: context.date)
                {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: status.icon)
                            .foregroundStyle(statusColor(status))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(status.title)
                                .fontWeight(.heavy)
                                .foregroundStyle(.primary)
                            Text(status.message)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .listRowBackground(Color.chart)
    }

    @ViewBuilder private var bridgeHeader: some View {
        if let appURL = cgmCurrent.type.appURL {
            Button { openApp(appURL) } label: {
                bridgeHeaderContent
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Open \(cgmCurrent.displayName)"))
        } else {
            bridgeHeaderContent
        }
    }

    private var bridgeHeaderContent: some View {
        XDrip4iOSBridgeHeaderView()
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore)
    }

    private func aboutSection(_ producer: XDrip4iOSCGMState.Producer) -> some View {
        Section("About this source") {
            if let link = cgmCurrent.type.externalLink {
                Button {
                    UIApplication.shared.open(link, options: [:], completionHandler: nil)
                } label: {
                    producerBannerContent(producer)
                }
                .buttonStyle(.plain)
            } else {
                producerBannerContent(producer)
            }
        }
        .listRowBackground(Color.chart)
    }

    private func producerBannerContent(_ producer: XDrip4iOSCGMState.Producer) -> some View {
        HStack(spacing: 12) {
            if let appName = producer.appName {
                Text(appName)
                    .font(.headline)
                    .foregroundStyle(.primary)
            }

            Spacer()

            if let version = producer.version, !version.isEmpty {
                Text(verbatim: version.hasPrefix("v") ? version : "v\(version)")
                    .foregroundStyle(.secondary)
            }
            if cgmCurrent.type.externalLink != nil {
                Image(systemName: "chevron.right")
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private func lifecycleBar(_ sensor: XDrip4iOSCGMState.Sensor, at now: Date) -> some View {
        if sensor.state == "expired" || sensor.hasExpired(at: now) {
            VStack(alignment: .leading) {
                Text("CGM Sensor Expired")
                    .foregroundStyle(guidanceColors.critical)
                SwiftUI.ProgressView(value: 1)
                    .scaleEffect(x: 1, y: 4, anchor: .center)
                    .padding(.top, 7)
                    .tint(guidanceColors.critical)
            }
            .padding(.bottom, 8)
        } else if sensor.showsLifecycleCountdown,
                  let interval = sensor.lifecycleInterval(at: now)
        {
            let title: LocalizedStringKey = sensor.state == "warmup" ? "Warming up" :
                sensor.isInGrace(at: now) ? "Grace period" : "Remaining"
            VStack(alignment: .leading) {
                HStack(alignment: .lastTextBaseline) {
                    Text(title)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if sensor.state == "warmup" {
                        let minutes = ceil(max(0, interval.end.timeIntervalSince(now)) / 60)
                        HStack(alignment: .lastTextBaseline) {
                            countdownPart(minutes, unit: "min")
                        }
                    } else {
                        expirationTimer(until: interval.end, at: now)
                    }
                }

                SwiftUI.ProgressView(value: XDrip4iOSCGMState.progress(from: interval.start, to: interval.end, at: now))
                    .scaleEffect(x: 1, y: 4, anchor: .center)
                    .padding(.top, 7)
                    .tint(.accentColor)
            }
            .padding(.bottom, 8)
        }
    }

    private var configurationSection: some View {
        Section {
            if let source = state.xDrip4iOSCGMState?.source, let description = sourceDescription(source) {
                informationRow("Data Source", value: description)
            }

            if heartbeatAddress != nil {
                Button {
                    shouldDisplayCGMAddress = true
                } label: {
                    HStack {
                        Text("Heartbeat")
                            .foregroundStyle(.primary)
                        Spacer()
                        Text("Enabled")
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                HStack {
                    Text("Heartbeat")
                    Spacer()
                    Text("Not used")
                        .foregroundStyle(.secondary)
                }
            }

            if !hasProducerIdentity, let link = cgmCurrent.type.externalLink {
                Button {
                    UIApplication.shared.open(link, options: [:], completionHandler: nil)
                } label: {
                    HStack {
                        Text("About this source")
                        Spacer()
                        Image(systemName: "chevron.right")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } header: {
            Text("Configuration")
        } footer: {
            Text("A heartbeat tells Trio to start a loop cycle. This is required for closed loop.")
        }
        .listRowBackground(Color.chart)
    }

    @ViewBuilder private func sensorSection(_ information: XDrip4iOSCGMState) -> some View {
        let sensor = information.sensor
        let calibration = information.calibrationState
        let quality = information.qualityCode
        let hasSensorInformation = sensor != nil || information.transmitter != nil ||
            calibration == "required" || calibration == "error" ||
            (quality != nil && quality != "reliable")

        if hasSensorInformation {
            Section("Sensor") {
                optionalValueRow("Sensor State", value: sensor?.state.map(XDrip4iOSCGMState.displayCode))
                optionalValueRow("Sensor Type", value: sensor?.model ?? sensor?.type.map(XDrip4iOSCGMState.displayCode))
                optionalValueRow("Sensor Serial", value: sensor?.serialNumber)
                optionalDateRow("Start Date", date: sensor?.startedAt)

                if sensor?.state == "warmup" {
                    optionalDateRow("Warming up", date: sensor?.warmupEndsAt)
                }

                optionalDateRow("Expires", date: sensor?.expiresAt)
                optionalDateRow("Grace", date: sensor?.graceEndsAt)

                if let sensor, sensor.showsLifecycleCountdown, sensor.state != "warmup",
                   let end = information.lifecycleEnd
                {
                    liveDurationRow("Remaining", sensor: sensor, target: end)
                }

                optionalValueRow("Transmitter ID", value: information.transmitter?.identifier)
                if let battery = information.transmitter?.battery {
                    informationRow("Battery", value: batteryDescription(value: battery.value, unit: battery.unit))
                }

                if calibration == "required" || calibration == "error", let calibration {
                    informationRow("Calibration", value: XDrip4iOSCGMState.displayCode(calibration))
                }

                if let quality, quality != "reliable" {
                    informationRow("Quality", value: XDrip4iOSCGMState.displayCode(quality))
                }
            }
            .listRowBackground(Color.chart)
        }
    }

    @ViewBuilder private func readingsSection(_ information: XDrip4iOSCGMState) -> some View {
        if let latestReading = information.recentReadings.first {
            Section("Readings") {
                informationRow("Glucose Reading", value: latestReading.glucoseMgDl.formatted(withUnits: state.units))
                relativeDateRow("Time", date: latestReading.date)

                NavigationLink {
                    XDrip4iOSHistoricalReadingsView(
                        readings: information.recentReadings,
                        units: state.units
                    )
                } label: {
                    HStack {
                        Text("History")
                            .foregroundStyle(.primary)
                        Spacer()
                        Text("\(information.recentReadings.count) readings")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .listRowBackground(Color.chart)
        }
    }

    private func sourceDescription(_ source: XDrip4iOSCGMState.Source) -> String? {
        let mode: String?
        switch source.mode {
        case "direct": mode = String(localized: "Master")
        case "follower": mode = String(localized: "Follower")
        default: mode = nil
        }
        let kind: String?
        switch source.kind {
        case "nightscout": kind = "Nightscout"
        case "libre_link_up": kind = "LibreLinkUp"
        case "libre_link_up_russia": kind = "LibreLinkUp Russia"
        case "dexcom_share": kind = "Dexcom Share"
        case "medtrum_easyview": kind = "Medtrum EasyView"
        case "shared_calendar": kind = String(localized: "Shared Calendar")
        case "carelink": kind = "CareLink"
        case "dexcom_g5": kind = "Dexcom G5"
        case "dexcom_g6": kind = "Dexcom G6"
        case "dexcom_g5_g6": kind = "Dexcom G5 / G6"
        case "dexcom_one": kind = "Dexcom ONE"
        case "dexcom_g7": kind = "Dexcom G7"
        case "dexcom_one_plus": kind = "Dexcom ONE+"
        case "dexcom_stelo": kind = "Dexcom Stelo"
        case "libre_2": kind = "Libre 2"
        case "libre_miaomiao": kind = "Libre / MiaoMiao"
        case "libre_bubble": kind = "Libre / Bubble"
        case "medtrum_nano": kind = "Medtrum Nano"
        default: kind = nil
        }
        return kind ?? mode
    }

    private var hasProducerIdentity: Bool {
        guard let producer = state.xDrip4iOSCGMState?.producer else { return false }
        return producer.appName != nil || producer.version != nil
    }

    @ViewBuilder private func optionalValueRow(_ title: LocalizedStringKey, value: String?) -> some View {
        if let value, !value.isEmpty { informationRow(title, value: value) }
    }

    @ViewBuilder private func optionalDateRow(_ title: LocalizedStringKey, date: Date?) -> some View {
        if let date {
            informationRow(title, value: date.formatted(.dateTime.day().month(.abbreviated).hour().minute()))
        }
    }

    private func relativeDateRow(_ title: LocalizedStringKey, date: Date) -> some View {
        HStack {
            Text(title)
            Spacer()
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(relativeDescription(for: date, relativeTo: context.date))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func liveDurationRow(_ title: LocalizedStringKey, sensor: XDrip4iOSCGMState.Sensor, target: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            if !sensor.hasExpired(at: context.date) {
                HStack {
                    Text(title)
                    Spacer()
                    Text(duration(from: context.date, to: target))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
    }

    private func informationRow(_ title: LocalizedStringKey, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }

    private func expirationTimer(until end: Date, at now: Date) -> some View {
        let minutes = max(0, end.timeIntervalSince(now)) / 60
        let days = floor(minutes / 1440)
        let hours = floor(minutes / 60).truncatingRemainder(dividingBy: 24)

        return HStack(alignment: .lastTextBaseline, spacing: 6) {
            if days > 0, let dayCount = Int(exactly: days) {
                Text("\(dayCount) days")
                    .monospacedDigit()
            }
            if hours > 0, let hourCount = Int(exactly: hours) {
                Text("\(hourCount) hours")
                    .monospacedDigit()
            }
            if days == 0 {
                let remainder = floor(minutes.truncatingRemainder(dividingBy: 60))
                countdownPart(remainder, unit: "min")
            }
        }
    }

    private func countdownPart(_ value: Double, unit: LocalizedStringKey) -> some View {
        Group {
            Text(value.formatted(.number.precision(.fractionLength(0))))
                .font(.system(size: 28, weight: .heavy))
                .foregroundStyle(.primary)
                .monospacedDigit()
            Text(unit)
                .foregroundStyle(.secondary)
        }
    }

    private func statusColor(_ status: XDrip4iOSCGMState.Presentation) -> Color {
        switch status.severity {
        case .critical: return guidanceColors.critical
        case .warning: return guidanceColors.warning
        case .normal: return status.showOnHome ? .secondary : .green
        }
    }

    private func batteryDescription(value: Double, unit: String?) -> String {
        switch unit {
        case "millivolts",
             "percent":
            guard let roundedValue = Int(exactly: value.rounded()) else { return String(localized: "Unavailable") }
            return unit == "percent" ? "\(roundedValue)%" : "\(roundedValue) mV"
        default: return value.formatted()
        }
    }

    private func duration(from start: Date, to end: Date) -> String {
        let seconds = max(0, end.timeIntervalSince(start))
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds >= 24 * 60 * 60 ? [.day, .hour] : [.hour, .minute]
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        return formatter.string(from: seconds) ?? String(localized: "Unavailable")
    }

    private func relativeDescription(for date: Date, relativeTo referenceDate: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: referenceDate)
    }
}

private struct XDrip4iOSBridgeHeaderView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var animationStart = Date()
    private let cycleDuration = 3.0
    private let logoSize: CGFloat = 64
    private let bridgeWidth: CGFloat = 208
    private let signalWidth: CGFloat = 26
    private let glowColor = Color(red: 57 / 255, green: 195 / 255, blue: 227 / 255)

    var body: some View {
        // Pause the decorative animation for Reduce Motion and inactive scenes.
        TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion || scenePhase != .active)) { context in
            let phase = reduceMotion || scenePhase != .active ? 0 :
                max(0, context.date.timeIntervalSince(animationStart))
                .truncatingRemainder(dividingBy: cycleDuration) / cycleDuration
            let sending = pulse(at: phase, start: 0.02, peak: 0.07, shoulder: 0.10, end: 0.20)
            let receiving = pulse(at: phase, start: 0.21, peak: 0.29, shoulder: 0.47, end: 0.95)

            ZStack {
                connection(at: phase)
                    .frame(width: bridgeWidth - 2 * logoSize + 5, height: 2)

                HStack(spacing: 0) {
                    logo("xDrip4iOSLogo", shape: RoundedRectangle(cornerRadius: 14), pulse: sending)
                    Spacer(minLength: 0)
                    logo("trioCircledNoBackground", shape: Circle(), pulse: receiving)
                }
            }
            .frame(width: bridgeWidth, height: logoSize + 48)
        }
    }

    private func logo<S: Shape>(_ name: String, shape: S, pulse: Double) -> some View {
        Image(name)
            .resizable()
            .scaledToFit()
            .frame(width: logoSize, height: logoSize)
            .clipShape(shape)
            .background {
                shape.stroke(glowColor, lineWidth: 2)
                    .scaleEffect(1.08)
                    .blur(radius: 5)
                    .shadow(color: glowColor.opacity(0.65), radius: 12)
                    .shadow(color: glowColor.opacity(0.3), radius: 26)
                    .opacity(0.85 * pulse)
            }
            .scaleEffect(1 + 0.025 * pulse)
    }

    private func connection(at phase: Double) -> some View {
        GeometryReader { geometry in
            let progress = UnitCurve.bezier(
                startControlPoint: UnitPoint(x: 0.4, y: 0),
                endControlPoint: UnitPoint(x: 0.2, y: 1)
            ).value(at: min(max((phase - 0.07) / 0.25, 0), 1))
            ZStack(alignment: .leading) {
                Rectangle().fill(glowColor.opacity(0.22))
                Rectangle()
                    .fill(LinearGradient(colors: [glowColor.opacity(0), glowColor], startPoint: .leading, endPoint: .trailing))
                    .frame(width: signalWidth)
                    .offset(x: -signalWidth + (geometry.size.width + signalWidth) * progress)
                    .opacity(phase >= 0.07 && phase <= 0.32 ? 1 : 0)
            }
            .clipped()
        }
    }

    private func pulse(at phase: Double, start: Double, peak: Double, shoulder: Double, end: Double) -> Double {
        guard phase > start, phase < end else { return 0 }
        if phase < peak {
            return UnitCurve.easeInOut.value(at: (phase - start) / (peak - start))
        }
        if phase < shoulder {
            return 1 - 0.3 * UnitCurve.easeInOut.value(at: (phase - peak) / (shoulder - peak))
        }
        return 0.7 * (1 - UnitCurve.easeInOut.value(at: (phase - shoulder) / (end - shoulder)))
    }
}

private struct XDrip4iOSHistoricalReadingsView: View {
    let readings: [XDrip4iOSCGMState.RecentReading]
    let units: GlucoseUnits

    var body: some View {
        List(readings) { reading in
            HStack(alignment: .firstTextBaseline) {
                Text(reading.date.formatted(.dateTime.day().month(.abbreviated).hour().minute()))
                Spacer()
                Text(reading.glucoseMgDl.formatted(withUnits: units))
                    .foregroundStyle(.secondary)
            }
            .listRowBackground(Color.chart)
        }
        .navigationTitle("Readings")
        .navigationBarTitleDisplayMode(.inline)
    }
}
