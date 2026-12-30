import LoopKit
import SwiftUI

/// The Afrezza page of the quick-pick gallery. It only collects cartridges; the slide button that
/// logs them sits below the gallery, outside the swipe area.
struct QuickPickAfrezzaCard: View {
    @Binding var picks: AfrezzaCartridgePicks
    let maxExternalInsulin: Decimal

    @ScaledMetric(relativeTo: .title2) private var removeButtonSize: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                ForEach(AfrezzaCartridge.allCases) { cartridge in
                    VStack(spacing: 4) {
                        QuickPickPill(
                            amount: cartridge.units.formatted(.number),
                            unit: String(
                                localized: "U",
                                comment: "Insulin unit abbreviation shown next to a quick-pick bolus amount"
                            ),
                            unitSpoken: String(localized: "units", comment: "Accessibility: insulin unit spoken"),
                            isSelected: picks.count(of: cartridge) > 0,
                            accentColor: cartridge.color,
                            selectedTextColor: cartridge.selectedTextColor,
                            style: .cartridge,
                            action: { picks.add(cartridge) }
                        )
                        .accessibilityHint(Text("Adds one cartridge", comment: "Accessibility: Afrezza cartridge button"))

                        countRow(for: cartridge)
                    }
                }
            }

            Text(
                "Tap once for each cartridge you inhaled. Trio only logs them, at the current time. Your pump does not deliver them.",
                comment: "Subtitle of the Afrezza quick-pick card"
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            LabeledContent("Counts as insulin on board") {
                Text(
                    "\(Treatments.StateModel.countedInsulin(amount: picks.labelledTotal, insulinType: .afrezza).formatted(.insulin)) U"
                )
            }
            .font(.subheadline)

            if Home.StateModel.exceedsMaxExternal(afrezzaDose: picks.labelledTotal, maxExternal: maxExternalInsulin) {
                Text("Max External Bolus of \(maxExternalInsulin.formatted(.insulin)) U Exceeded")
                    .font(.subheadline)
                    .foregroundStyle(.red)
            }
        }
        .padding()
    }

    /// Always takes up its space, so the sheet does not change height when the first cartridge is picked
    @ViewBuilder private func countRow(for cartridge: AfrezzaCartridge) -> some View {
        let count = picks.count(of: cartridge)
        if count > 0 {
            Button {
                picks.remove(cartridge)
            } label: {
                countLabel(count)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(
                "Remove one \(cartridge.units.formatted(.number)) units cartridge",
                comment: "Accessibility: Afrezza card, takes back one picked cartridge"
            ))
            .accessibilityValue(Text("\(count) picked", comment: "Accessibility: how many cartridges of this size are picked"))
        } else {
            countLabel(1).hidden()
        }
    }

    private func countLabel(_ count: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "minus.circle.fill")
                .resizable()
                .scaledToFit()
                .frame(width: removeButtonSize, height: removeButtonSize)
                .foregroundStyle(.secondary)
            Text(verbatim: "× \(count)")
                .font(.title3.bold().monospacedDigit())
        }
        .lineLimit(1)
        .minimumScaleFactor(0.3)
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
    }
}

private extension AfrezzaCartridge {
    /// The cartridge's own color, sampled from the cartridges themselves, so the pill matches what
    /// the user holds. Fixed in both appearances: the plastic does not change color in the dark.
    var color: Color {
        switch self {
        case .units4: return Color(red: 0.431, green: 0.627, blue: 0.839) // cornflower
        case .units8: return Color(red: 0.004, green: 0.569, blue: 0.549) // teal
        case .units12: return Color(red: 0.992, green: 0.722, blue: 0.082) // amber
        }
    }

    /// All three cartridge colors are light enough that dark text reads best on them: at least
    /// 5.4:1 against black, against 3.9:1 or less for white.
    var selectedTextColor: Color { .black }
}
