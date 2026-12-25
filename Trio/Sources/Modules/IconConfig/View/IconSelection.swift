import SwiftUI

struct IconSelection: View {
    @EnvironmentObject private var model: Icons

    var body: some View {
        IconCarousel(model: model)
            .navigationTitle("App Icon")
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// Swipe between the designs, tap one of the styles below to set it as the icon. It opens on the current icon.
private struct IconCarousel: View {
    @ObservedObject var model: Icons
    @Environment(\.colorScheme) private var colorScheme
    /// Nil until the first swipe or tap. Setting it to open on the current icon doesn't scroll there, `start` does.
    @State private var scrolledDesign: IconDesign?
    /// The style last tapped. It stays while swiping, also past a design that doesn't have it.
    @State private var style: IconStyle
    @State private var hasMoreStyles = false

    /// The current icon's place in the row of designs.
    private let start: UnitPoint
    private let iconSize: CGFloat = 186
    private let styleSize: CGFloat = 80

    init(model: Icons) {
        self.model = model
        _style = State(initialValue: model.appIcon.style)
        let designs = IconDesign.allCases
        let index = designs.firstIndex(of: model.appIcon.design) ?? 0
        start = UnitPoint(x: CGFloat(index) / CGFloat(designs.count - 1), y: 0.5)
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
                    hint
                }
                .padding(.vertical, 40)
                // in the middle of the screen, scrolls where it doesn't fit
                .frame(minHeight: geometry.size.height)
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
        .defaultScrollAnchor(start)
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
            .opacity(colorScheme == .dark ? 0.28 : 0.15)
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

    private var hint: some View {
        HStack {
            Image(systemName: "hand.tap.fill")
                .accessibilityHidden(true)
            Text("Tap a style to use it as the app icon.")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
    }

    // MARK: - Styles

    private func styles(width: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(design.icons, content: styleButton)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                // a short row is centered, a long one scrolls
                .frame(minWidth: width)
                .background {
                    GeometryReader { row in
                        Color.clear.onChange(
                            of: row.frame(in: .scrollView(axis: .horizontal)).maxX > width + 20,
                            initial: true
                        ) { _, hasMore in hasMoreStyles = hasMore }
                    }
                }
            }
            // while more styles follow on the right, the row fades out there behind an arrow
            .mask {
                HStack(spacing: 0) {
                    Color.black
                    LinearGradient(
                        colors: [.black, .black.opacity(hasMoreStyles ? 0 : 1)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 70)
                }
            }
            .overlay(alignment: .topTrailing) {
                if hasMoreStyles {
                    Button {
                        withAnimation { proxy.scrollTo(design.icons.last?.id, anchor: .trailing) }
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.headline)
                            .foregroundStyle(Color.primary)
                            .padding(.trailing, 8)
                            .frame(width: 44, height: styleSize, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 12)
                    // VoiceOver reaches every style without it
                    .accessibilityHidden(true)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: hasMoreStyles)
            .onAppear { proxy.scrollTo(icon.id, anchor: .center) }
            .onChange(of: design) { proxy.scrollTo(icon.id, anchor: .center) }
        }
    }

    private func styleButton(_ option: Icon_) -> some View {
        let isCurrent = option == model.appIcon
        return Button {
            style = option.style
            model.setAlternateAppIcon(icon: option)
        } label: {
            VStack(spacing: 12) {
                option.image
                    .resizable()
                    .scaledToFit()
                    .frame(width: styleSize, height: styleSize)
                    .overlay {
                        if isCurrent {
                            RoundedRectangle(cornerRadius: 25, style: .continuous)
                                .strokeBorder(Color.tabBar, lineWidth: 3)
                                .padding(-5)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if isCurrent {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 26, weight: .semibold))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.tabBar)
                                .offset(x: 10, y: -10)
                        }
                    }
                Text(option.style.name)
                    .font(.footnote)
                    .fontWeight(isCurrent ? .semibold : .regular)
                    .foregroundStyle(isCurrent ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(minWidth: styleSize + 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(option.style.name))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

#Preview {
    NavigationStack {
        IconSelection()
            .environmentObject(Icons())
    }
}
