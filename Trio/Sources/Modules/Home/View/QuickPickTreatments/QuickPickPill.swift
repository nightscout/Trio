import SwiftUI

/// One selectable amount in a quick-pick card.
struct QuickPickPill: View {
    /// What the pill stands for, which is what the two styles differ about.
    enum Style {
        /// An amount to pick, where the unit only says what the number means and the accent
        /// color marks the one that has been picked.
        case amount
        /// A cartridge, identified by its color and by the size printed on it: it keeps its
        /// color when it is not picked, and the unit is part of that printed size, so it
        /// carries the same weight as the number.
        case cartridge
    }

    let amount: String
    let unit: String
    let unitSpoken: String
    let isSelected: Bool
    let accentColor: Color
    var selectedTextColor: Color = .white
    var style: Style = .amount
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(amount)
                    .font(.title2.bold())
                Text(unit)
                    .font(style == .cartridge ? .title2.bold() : .title2)
                    .foregroundStyle(isSelected ? selectedTextColor.opacity(0.85) : .secondary)
            }
            .lineLimit(1)
            // a dose must never be cut to "…", so it may shrink a lot before that happens
            .minimumScaleFactor(0.3)
            .padding(.vertical, 12)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(isSelected ? accentColor : unselectedBackground)
            .foregroundStyle(isSelected ? selectedTextColor : .primary)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                if isSelected || style == .cartridge {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(accentColor, lineWidth: 2.5)
                }
            }
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.15), value: isSelected)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(amount) \(unitSpoken)"))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    /// Faint enough that `.primary` text stays readable over it in both appearances, and that a
    /// picked pill, which is filled with the same color, still stands out beside it.
    private var unselectedBackground: Color {
        style == .cartridge ? accentColor.opacity(0.18) : Color(.secondarySystemFill)
    }
}
