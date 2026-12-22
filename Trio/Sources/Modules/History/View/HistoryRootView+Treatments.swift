import CoreData
import LoopKit
import SwiftUI

extension History.RootView {
    var treatmentsList: some View {
        List {
            HStack {
                filterTreatmentsButton
                Spacer()
                Text("Time").foregroundStyle(.secondary)
            }
            if !filteredPumpEvents.isEmpty {
                ForEach(filteredPumpEvents) { item in
                    treatmentView(item)
                }
            } else {
                ContentUnavailableView(
                    String(localized: "No data."),
                    systemImage: "syringe"
                )
            }
        }.listRowBackground(Color.chart)
    }

    var filteredPumpEvents: [PumpEventStored] {
        pumpEventStored.filter { item in
            // First filter by date
            let passesDateFilter = !showFutureEntries ? item.timestamp ?? Date() <= Date() : true

            guard passesDateFilter else { return false }

            // Then filter by treatment type
            if let bolus = item.bolus {
                if bolus.isSMB {
                    return selectedTreatmentTypes.contains(.smb)
                } else if bolus.isExternal {
                    return selectedTreatmentTypes.contains(.externalBolus)
                } else {
                    return selectedTreatmentTypes.contains(.bolus)
                }
            } else if item.tempBasal != nil {
                return selectedTreatmentTypes.contains(.tempBasal)
            } else if item.type == "PumpSuspend" {
                return selectedTreatmentTypes.contains(.suspend)
            } else {
                return selectedTreatmentTypes.contains(.other)
            }
        }
    }

    @ViewBuilder func treatmentView(_ item: PumpEventStored) -> some View {
        HStack {
            if let bolus = item.bolus, let amount = bolus.amount {
                Image(systemName: "circle.fill").foregroundColor(Color.insulin)
                    .accessibilityHidden(true)
                Text(bolus.isSMB ? "SMB" : item.type ?? "Bolus")
                Text(
                    amount.decimalValue.formatted(.insulin) +
                        String(localized: " U", comment: "Insulin unit")
                )
                .foregroundColor(.secondary)
                if bolus.isExternal {
                    if let insulinName = item.insulinType.flatMap({ InsulinType(identifier: $0) })?.title {
                        Text(insulinName).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Text(String(localized: "External", comment: "External Insulin")).foregroundColor(.secondary)
                }
                if bolus.isProgrammedByPumpUI {
                    Image(systemName: "keyboard.onehanded.left")
                        .foregroundColor(.secondary)
                        .accessibilityLabel(
                            String(
                                localized: "Programmed on pump",
                                comment: "Accessibility label for bolus programmed on the pump itself"
                            )
                        )
                }
            } else if let tempBasal = item.tempBasal, let rate = tempBasal.rate {
                Image(systemName: "circle.fill").foregroundColor(Color.insulin.opacity(0.4))
                Text(
                    tempBasal
                        .isScheduledBasal ? String(
                            localized: "Basal",
                            comment: "Treatment label in history for scheduled basal"
                        ) :
                        String(
                            localized: "Temp Basal",
                            comment: "Treatment label in history for temporary basal"
                        )
                )
                .accessibilityHidden(true)
                Text(
                    rate.decimalValue.formatted(.insulin) +
                        String(localized: " U/hr", comment: "Unit insulin per hour")
                )
                .foregroundColor(.secondary)
                if tempBasal.duration > 0 {
                    let duration = Duration.seconds(Int(tempBasal.duration) * 60)
                    Text(duration.formattedTimeSpan()).foregroundColor(.secondary)
                        .accessibilityLabel(duration.formattedSpokenTimeSpan())
                }
            } else {
                Image(systemName: "circle.fill").foregroundColor(Color.loopGray)
                    .accessibilityHidden(true)
                Text(item.type ?? "Pump Event")
            }
            Spacer()
            Text(item.timestamp ?? Date(), format: .timeOfDay).moveDisabled(true)
        }
        .contextMenu {
            if item.bolus != nil {
                Button(
                    "Delete",
                    systemImage: "trash.fill",
                    role: .destructive,
                    action: { requestDelete(.insulin(item)) }
                ).tint(.red)
            }
        }
        .swipeActions {
            if item.bolus != nil {
                Button(
                    "Delete",
                    systemImage: "trash.fill",
                    role: .none,
                    action: { requestDelete(.insulin(item)) }
                ).tint(.red)
            }
        }
    }
}
