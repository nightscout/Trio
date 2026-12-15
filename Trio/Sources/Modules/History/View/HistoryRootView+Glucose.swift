import CoreData
import SwiftUI

extension History.RootView {
    /// CGM readings dated past the tolerance; these stall the loop until removed.
    var futureGlucoseCount: Int {
        let cutoff = Date().addingTimeInterval(History.StateModel.futureGlucoseTolerance)
        return glucoseStored.filter { ($0.date ?? .distantPast) > cutoff }.count
    }

    var glucoseList: some View {
        List {
            if futureGlucoseCount > 0 {
                Section {
                    Button(role: .destructive) {
                        showFutureGlucoseDeletion = true
                    } label: {
                        Label(
                            String(
                                localized: "Remove \(futureGlucoseCount) future-dated readings",
                                comment: "Button to delete glucose readings dated in the future"
                            ),
                            systemImage: "exclamationmark.triangle.fill"
                        )
                    }
                } footer: {
                    Text(
                        "These readings have timestamps in the future and block new CGM data from being stored.",
                        comment: "Explains why future-dated glucose readings should be removed"
                    )
                }
            }

            HStack {
                Text("Values")
                Spacer()
                Text("Time")
            }.foregroundStyle(.secondary)

            if !glucoseStored.isEmpty {
                ForEach(glucoseStored) { glucose in
                    let manualOrTrend = glucose.isManual
                        ? String(localized: "manual entry", comment: "Accessibility: manually entered glucose")
                        : (glucose.directionEnum?.symbol ?? "--")
                    HStack {
                        Text(Decimal(glucose.glucose).formatted(for: state.units))

                        /// check for manual glucose
                        if glucose.isManual {
                            Image(systemName: "drop.fill").symbolRenderingMode(.monochrome).foregroundStyle(.red)
                        } else {
                            Text("\(glucose.directionEnum?.symbol ?? "--")")
                        }

                        if state.settingsManager.settings.smoothGlucose, !glucose.isManual,
                           let smoothedGlucose = glucose.smoothedGlucose, smoothedGlucose != 0
                        {
                            let smoothedGlucoseForDisplay = smoothedGlucose.decimalValue.formatted(for: state.units)

                            (
                                Text("(") +
                                    Text(Image(systemName: "sparkles")) +
                                    Text(" ") +
                                    Text(smoothedGlucoseForDisplay) +
                                    Text(")")
                            ).foregroundStyle(.secondary)
                                .padding(.leading, 10)
                        }

                        Spacer()

                        Text(glucose.date ?? Date(), format: .timeOfDay)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(
                        Decimal(glucose.glucose).formatted(for: state.units)
                            + ", " + manualOrTrend
                            + ", " + (glucose.date ?? Date()).formatted(.timeOfDay)
                    ))
                    .contextMenu {
                        Button(
                            "Delete",
                            systemImage: "trash.fill",
                            role: .destructive,
                            action: { requestDelete(.glucose(glucose)) }
                        ).tint(.red)
                    }
                    .swipeActions {
                        Button(
                            "Delete",
                            systemImage: "trash.fill",
                            role: .none,
                            action: { requestDelete(.glucose(glucose)) }
                        ).tint(.red)
                    }
                }
            } else {
                ContentUnavailableView(
                    String(localized: "No data."),
                    systemImage: "drop.fill"
                )
            }
        }.listRowBackground(Color.chart)
    }
}
