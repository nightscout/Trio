import SwiftUI

struct IconSelection: View {
    @EnvironmentObject var model: Icons

    /// Four columns on an iPhone, fewer with large text.
    @ScaledMetric(relativeTo: .caption) private var columnWidth: CGFloat = 72

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                // Before iOS 26 the system draws no glass icons, so Liquid Glass is one of the icons in the grid.
                if #available(iOS 26.0, *) {
                    liquidGlassCard
                    iconGrid(title: Text("Classic"), icons: Icon_.allCases.filter { $0 != .liqglass })
                } else {
                    iconGrid(title: Text("Icons"), icons: Icon_.allCases)
                }
            }
            .padding()
        }
        .navigationTitle("App Icon")
        .navigationBarTitleDisplayMode(.automatic)
    }

    private var liquidGlassCard: some View {
        let isSelected = model.appIcon == .liqglass

        return Button {
            model.setAlternateAppIcon(icon: .liqglass)
        } label: {
            HStack(spacing: 16) {
                IconImage(icon: .liqglass, isSelected: isSelected)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(Icon_.liqglass.name).font(.headline)
                        Text(verbatim: "iOS 26").font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Adapts to your Home Screen look: Default, Dark, Tinted and Clear.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.chart, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.primary.opacity(0.12))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(Icon_.liqglass.name))
        .accessibilityHint(Text("Adapts to your Home Screen look: Default, Dark, Tinted and Clear."))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func iconGrid(title: Text, icons: [Icon_]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            title
                .font(.footnote)
                .textCase(.uppercase)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: columnWidth), spacing: 8, alignment: .top)], spacing: 20) {
                ForEach(icons) { icon in
                    let isSelected = model.appIcon == icon

                    Button {
                        model.setAlternateAppIcon(icon: icon)
                    } label: {
                        VStack(spacing: 8) {
                            IconImage(icon: icon, isSelected: isSelected)
                            VStack(spacing: 2) {
                                Text(icon.name)
                                    .font(.caption)
                                    .fontWeight(isSelected ? .semibold : .regular)
                                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                                // only in the grid before iOS 26
                                if icon == .liqglass {
                                    Text("Static before iOS 26")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(icon.name))
                    .accessibilityHint(icon == .liqglass ? Text("Static before iOS 26") : Text(verbatim: ""))
                    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                }
            }
        }
    }
}

#Preview {
    NavigationStack {
        IconSelection()
            .environmentObject(Icons())
    }
}
