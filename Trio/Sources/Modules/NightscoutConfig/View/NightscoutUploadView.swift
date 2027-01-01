import SwiftUI

struct NightscoutUploadView: View {
    @ObservedObject var state: NightscoutConfig.StateModel

    @State private var shouldDisplayHint: Bool = false
    @State var hintDetent = PresentationDetent.large
    @State var selectedVerboseHint: AnyView?
    @State var hintLabel: String?
    @State private var decimalPlaceholder: Decimal = 0.0
    @State private var booleanPlaceholder: Bool = false

    @Environment(\.colorScheme) var colorScheme
    @Environment(AppState.self) var appState

    var body: some View {
        List {
            SettingInputSection(
                decimalValue: $decimalPlaceholder,
                booleanValue: $state.isUploadEnabled,
                shouldDisplayHint: $shouldDisplayHint,
                selectedVerboseHint: Binding(
                    get: { selectedVerboseHint },
                    set: {
                        selectedVerboseHint = $0.map { AnyView($0) }
                        hintLabel = String(localized: "Allow Uploading to Nightscout")
                        shouldDisplayHint = true
                    }
                ),
                units: state.units,
                type: .boolean,
                label: String(localized: "Allow Uploading to Nightscout"),
                miniHint: String(localized: "Enable uploading of selected data sets to Nightscout."),
                verboseHint:
                VStack(alignment: .leading, spacing: 10) {
                    Text("Default: OFF").bold()
                    Text(
                        "The Upload Treatments toggle enables uploading of the following data sets to your connected Nightscout URL:"
                    )
                    VStack(alignment: .leading, spacing: 5) {
                        Text("• Carbs")
                        Text("• Temp Targets")
                        Text("• Device Status")
                        Text("• Preferences")
                        Text("• Settings")
                    }
                }
            )

            SettingInputSection(
                decimalValue: $decimalPlaceholder,
                booleanValue: $state.uploadGlucose,
                shouldDisplayHint: $shouldDisplayHint,
                selectedVerboseHint: Binding(
                    get: { selectedVerboseHint },
                    set: {
                        selectedVerboseHint = $0.map { AnyView($0) }
                        hintLabel = String(localized: "Upload Glucose")
                        shouldDisplayHint = true
                    }
                ),
                units: state.units,
                type: .boolean,
                label: String(localized: "Upload Glucose"),
                miniHint: String(localized: "Enable uploading of CGM readings to Nightscout."),
                verboseHint: VStack(alignment: .leading, spacing: 10) {
                    Text("Default: OFF").bold()
                    Text("Enabling this setting allows CGM readings from Trio to be used in Nightscout.")
                }
            )

            SettingInputSection(
                decimalValue: $decimalPlaceholder,
                booleanValue: $state.uploadCGMSensorStates,
                shouldDisplayHint: $shouldDisplayHint,
                selectedVerboseHint: Binding(
                    get: { selectedVerboseHint },
                    set: {
                        selectedVerboseHint = $0.map { AnyView($0) }
                        hintLabel = String(localized: "Upload CGM Sensor States")
                        shouldDisplayHint = true
                    }
                ),
                units: state.units,
                type: .boolean,
                label: String(localized: "Upload CGM Sensor States"),
                miniHint: String(localized: "Enable uploading of sensor errors and other CGM states to Nightscout as notes."),
                verboseHint: VStack(alignment: .leading, spacing: 10) {
                    Text("Default: OFF").bold()
                    Text(
                        "When your CGM reports a state where it cannot give a usable reading, such as a sensor error or warmup, Trio uploads that state to Nightscout as a note."
                    )
                    Text(
                        "Notes carry the state name the CGM itself uses, such as sensorFailed or warmup. Each state is noted once, and a state that returns after usable readings resume is noted again."
                    )
                    Text("Requires Allow Uploading to Nightscout. Supported for Dexcom G6 and G7.")
                }
            )

            SettingInputSection(
                decimalValue: $decimalPlaceholder,
                booleanValue: $state.uploadMinuteGlucose,
                shouldDisplayHint: $shouldDisplayHint,
                selectedVerboseHint: Binding(
                    get: { selectedVerboseHint },
                    set: {
                        selectedVerboseHint = $0.map { AnyView($0) }
                        hintLabel = String(localized: "Upload 1-Minute Glucose")
                        shouldDisplayHint = true
                    }
                ),
                units: state.units,
                type: .boolean,
                label: String(localized: "Upload 1-Minute Glucose"),
                miniHint: String(localized: "Enable uploading of the CGM readings in between Trio's 5-minute readings."),
                verboseHint: VStack(alignment: .leading, spacing: 10) {
                    Text("Default: OFF").bold()
                    Text(
                        "Your CGM measures every minute, but Trio uses about every fifth reading. This uploads the readings in between to Nightscout, marked as device Trio-LibreLoop-1min, so Nightscout shows a reading every minute. Trio's algorithm, alarms and statistics keep using the 5-minute readings."
                    )
                    Text(
                        "Follower apps made for 5-minute readings may then show smaller deltas, and their alarms for fast drops may not fire."
                    )
                    Text("Requires Allow Uploading to Nightscout and Upload Glucose. Supported for FreeStyle Libre 3 and 3+.")
                }
            )
        }
        .listSectionSpacing(sectionSpacing)
        .sheet(isPresented: $shouldDisplayHint) {
            SettingInputHintView(
                hintDetent: $hintDetent,
                shouldDisplayHint: $shouldDisplayHint,
                hintLabel: hintLabel ?? "",
                hintText: selectedVerboseHint ?? AnyView(EmptyView()),
                sheetTitle: String(localized: "Help", comment: "Help sheet title")
            )
        }
        .navigationTitle("Upload")
        .navigationBarTitleDisplayMode(.automatic)
        .settingsHighlightScroll()
        .scrollContentBackground(.hidden)
        .background(appState.trioBackgroundColor(for: colorScheme))
    }
}
