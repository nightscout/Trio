import SwiftUI

struct IconSelection: View {
    @EnvironmentObject private var model: Icons

    var body: some View {
        IconCarousel(model: model)
            .navigationTitle("App Icon")
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// Swipe between the designs, tap one of the styles below, then set the icon with the button. It opens on the current icon.
private struct IconCarousel: View {
    @ObservedObject var model: Icons
    @Environment(\.colorScheme) private var colorScheme
    /// Set in `onAppear`: as an initial value it would leave the first design in the middle.
    @State private var scrolledDesign: IconDesign?
    /// The style last tapped. It stays while swiping, also past a design that doesn't have it.
    @State private var style: IconStyle

    private let iconSize: CGFloat = 186

    init(model: Icons) {
        self.model = model
        _style = State(initialValue: model.appIcon.style)
    }

    private var design: IconDesign { scrolledDesign ?? model.appIcon.design }
    private var icon: Icon_ { design.icon(preferring: style) }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 28) {
                    designs(width: geometry.size.width)
                        .background { glow }
                    title
                    styles(width: geometry.size.width)
                    action
                }
                .padding(.vertical, 40)
            }
            // the glow reaches past the top
            .scrollClipDisabled()
        }
    }

    // MARK: - Designs

    private func designs(width: CGFloat) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(IconDesign.allCases) { design in
                    design.icon(preferring: style).image
                        .resizable()
                        .scaledToFit()
                        .frame(width: iconSize, height: iconSize)
                        .shadow(color: .black.opacity(0.2), radius: 10, y: 6)
                        .visualEffect { content, proxy in
                            // 0 in the middle, 1 or -1 one icon further: the neighbors are smaller and paler
                            let bounds = proxy.bounds(of: .scrollView(axis: .horizontal)) ?? .zero
                            let offset = max(-1, min(1, (proxy.size.width / 2 - bounds.midX) / proxy.size.width))
                            return content
                                .scaleEffect(1 - 0.3 * abs(offset), anchor: offset > 0 ? .leading : .trailing)
                                .opacity(1 - 0.5 * abs(offset))
                        }
                        .onTapGesture { withAnimation { scrolledDesign = design } }
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, max(0, (width - iconSize) / 2), for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: $scrolledDesign, anchor: .center)
        .onAppear { scrolledDesign = model.appIcon.design }
        .scrollClipDisabled()
        .frame(height: iconSize)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("App Icon"))
        .accessibilityValue(Text(design.name))
        .accessibilityAdjustableAction { direction in
            let all = IconDesign.allCases
            guard let index = all.firstIndex(of: design) else { return }
            let next = direction == .increment ? index + 1 : index - 1
            if all.indices.contains(next) { scrolledDesign = all[next] }
        }
    }

    /// The icon itself, blurred, so the glow has its colors.
    private var glow: some View {
        icon.image
            .resizable()
            .scaledToFit()
            .frame(width: iconSize * 1.5, height: iconSize * 1.5)
            .blur(radius: 60)
            .opacity(colorScheme == .dark ? 0.45 : 0.25)
            .animation(.easeInOut, value: icon)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var title: some View {
        VStack(spacing: 14) {
            Text(design.name)
                .font(.title.bold())
            HStack(spacing: 10) {
                ForEach(IconDesign.allCases) {
                    Circle()
                        .fill($0 == design ? Color.primary : Color.secondary.opacity(0.5))
                        .frame(width: 6, height: 6)
                }
            }
        }
        // the carousel reads the name
        .accessibilityHidden(true)
    }

    // MARK: - Styles

    private func styles(width: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(design.icons, content: styleButton)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 5)
                // a short row is centered, a long one scrolls
                .frame(minWidth: width)
            }
            .onAppear { proxy.scrollTo(icon.id, anchor: .center) }
            .onChange(of: design) { proxy.scrollTo(icon.id, anchor: .center) }
        }
    }

    private func styleButton(_ option: Icon_) -> some View {
        let isShown = option == icon
        return Button {
            style = option.style
        } label: {
            VStack(spacing: 10) {
                option.image
                    .resizable()
                    .scaledToFit()
                    .frame(width: 56, height: 56)
                    .overlay {
                        if isShown {
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(Color.tabBar, lineWidth: 3)
                                .padding(-5)
                        }
                    }
                Text(option.style.name)
                    .font(.caption)
                    .fontWeight(isShown ? .semibold : .regular)
                    .foregroundStyle(isShown ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(minWidth: 66)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(option.style.name))
        .accessibilityAddTraits(isShown ? .isSelected : [])
    }

    // MARK: - Set the icon

    private var action: some View {
        Group {
            if icon == model.appIcon {
                Label("Current Icon", systemImage: "checkmark")
                    .foregroundStyle(.secondary)
            } else {
                Button {
                    model.setAlternateAppIcon(icon: icon)
                } label: {
                    Text("Use This Icon")
                        .fontWeight(.semibold)
                        .foregroundStyle(.black)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .tint(Color.tabBar)
            }
        }
        // the same height either way, so nothing jumps
        .frame(minHeight: 52)
    }
}

#Preview {
    NavigationStack {
        IconSelection()
            .environmentObject(Icons())
    }
}
