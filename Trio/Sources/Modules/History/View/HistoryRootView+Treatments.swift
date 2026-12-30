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
        VStack(alignment: .leading, spacing: 2) {
            treatmentSummary(item)

            // a dose whose amount alone does not say how it was taken carries its own note, such as the
            // cartridges behind an inhaled Afrezza dose; every other bolus has none
            if item.bolus != nil, let note = treatmentNote(item), !note.isEmpty {
                Text(note)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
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

    /// The note as this row should read it. The summary line already names the insulin, so a note that opens
    /// with that same brand name is shown without it: "Afrezza: 1x12U + 2x8U + 3x4U" reads as
    /// "1x12U + 2x8U + 3x4U" under an Afrezza row. The stored note keeps its brand name, because Nightscout
    /// uploads no insulin type and the note is all a reader there has to go on.
    private func treatmentNote(_ item: PumpEventStored) -> String? {
        guard let note = item.note else { return nil }
        guard item.bolus?.isExternal == true,
              let brandName = item.insulinModel?.insulinType?.brandName,
              note.hasPrefix(brandName + ": ")
        else { return note }
        return String(note.dropFirst(brandName.count + 2))
    }

    @ViewBuilder private func treatmentSummary(_ item: PumpEventStored) -> some View {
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
                    if let insulinName = item.insulinModel?.insulinType?.brandName {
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
    }
}
