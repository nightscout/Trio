import SwiftUI

struct IconSelection: View {
    var body: some View {
        List {
            Section {
                ForEach(IconFamily.allCases) { IconFamilyRow(family: $0) }
            } footer: {
                if IconFamily.allCases.contains(where: \.supportsDynamic) {
                    Text(
                        "Dynamic icons adapt to your Home Screen look from iOS 26: Default, Dark, Tinted and Clear. Before iOS 26 they stay as shown."
                    )
                }
            }
            .listRowBackground(Color.chart)
        }
        .navigationTitle("App Icon")
        .navigationBarTitleDisplayMode(.automatic)
    }
}

/// One family of icons: a tap opens or closes it, and a tap on one of its styles sets the icon. A family of a single
/// icon sets it right away. The family of the current icon is marked, and open from the start.
private struct IconFamilyRow: View {
    let family: IconFamily
    @EnvironmentObject private var model: Icons
    @State private var isExpanded = false
    @State private var didOpenCurrent = false

    private var icons: [Icon_] { family.icons }
    private var selectedIcon: Icon_? { icons.first { $0 == model.appIcon } }
    private var hasStyles: Bool { icons.count > 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                if hasStyles {
                    isExpanded.toggle()
                } else {
                    model.setAlternateAppIcon(icon: icons[0])
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: selectedIcon != nil ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(Color.tabBar)
                        .frame(width: 20)
                    IconImage(icon: selectedIcon ?? icons[0], isSelected: false, size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(family.name).foregroundStyle(.primary)
                            if family.isReleaseIcon {
                                Tag(text: "Release")
                            }
                            if family.supportsDynamic {
                                Tag(text: "Dynamic")
                            }
                        }
                        if hasStyles {
                            Text(selectedIcon?.variantName ?? String(localized: "\(icons.count) styles"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if hasStyles {
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                Text(
                    [family.name, family.isReleaseIcon ? String(localized: "release icon") : nil,
                     family.supportsDynamic ? String(localized: "dynamic") : nil]
                        .compactMap { $0 }.joined(separator: ", ")
                )
            )
            .accessibilityValue(hasStyles ? Text(selectedIcon?.variantName ?? "") : Text(""))
            .accessibilityHint(hasStyles ? (isExpanded ? Text("Hides the styles") : Text("Shows the styles")) : Text(""))
            .accessibilityAddTraits(selectedIcon != nil ? [.isButton, .isSelected] : .isButton)

            if hasStyles, isExpanded {
                styles
            }
        }
        .animation(.easeInOut(duration: 0.15), value: isExpanded)
        .onAppear {
            guard !didOpenCurrent else { return }
            didOpenCurrent = true
            isExpanded = selectedIcon != nil
        }
    }

    private var styles: some View {
        HStack(alignment: .top, spacing: 20) {
            ForEach(icons) { icon in
                let isSelected = icon == model.appIcon

                Button {
                    model.setAlternateAppIcon(icon: icon)
                } label: {
                    VStack(spacing: 8) {
                        IconImage(icon: icon, isSelected: isSelected, size: 52)
                        Text(icon.variantName)
                            .font(.caption)
                            .fontWeight(isSelected ? .semibold : .regular)
                            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(icon.name))
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(.leading, 32)
        .padding(.vertical, 4)
    }
}

/// Marks a family: "Dynamic" for the dynamic format (the list's footer explains it), "Release" for a release icon.
private struct Tag: View {
    let text: LocalizedStringKey

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.tabBar.opacity(0.2), in: Capsule())
    }
}

#Preview {
    NavigationStack {
        IconSelection()
            .environmentObject(Icons())
    }
}
