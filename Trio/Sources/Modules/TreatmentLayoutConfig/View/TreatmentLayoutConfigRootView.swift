import SwiftUI
import Swinject
import UniformTypeIdentifiers

extension TreatmentLayoutConfig {
    /// A small copy of the treatment screen. Drag a part to move it, drag one up from the tiles below to add
    /// it, drop it back on them to remove it. The other parts move out of the way while dragging.
    struct RootView: BaseView {
        let resolver: Resolver

        @StateObject var state = StateModel()

        @State private var draggedItem: TreatmentLayoutItem?
        /// The layout as it would be if the dragged part were dropped now. Saved only on a drop, so a drag
        /// that leaves the page changes nothing.
        @State private var draft: TreatmentLayout?
        @State private var isOverPalette = false
        @State private var rowFrames: [TreatmentLayoutItem: CGRect] = [:]
        @State private var layoutFrame = CGRect.zero
        @State private var paletteFrame = CGRect.zero

        private static let dragSpace = "treatmentLayoutDrag"

        private var shownLayout: TreatmentLayout { draft ?? state.layout }
        private var placedItems: [TreatmentLayoutItem] { shownLayout.placedItems(available: state.available) }
        private var removedItems: [TreatmentLayoutItem] { shownLayout.removedItems(available: state.available) }

        @Environment(\.colorScheme) var colorScheme
        @Environment(AppState.self) var appState

        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    layoutSection
                        .font(.footnote)
                    explanation
                    paletteSection
                }
                .padding()
                .contentShape(Rectangle())
                .coordinateSpace(name: Self.dragSpace)
                .onDrop(of: [.plainText], delegate: LayoutDropDelegate(
                    isDragging: draggedItem != nil,
                    move: preview,
                    exit: endPreview,
                    drop: commit
                ))
            }
            .scrollContentBackground(.hidden)
            .background(appState.trioBackgroundColor(for: colorScheme))
            .onAppear(perform: configureView)
            .navigationTitle("Treatment Layout")
            .navigationBarTitleDisplayMode(.automatic)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Reset") {
                        change { $0 = .default }
                    }
                    .disabled(state.layout == .default)
                    .accessibilityLabel(Text("Reset to the default layout"))
                }
            }
        }

        private func change(_ update: (inout TreatmentLayout) -> Void) {
            withAnimation(.easeInOut(duration: 0.2)) {
                update(&state.layout)
            }
        }

        // MARK: - Layout

        /// The treatment screen in small: the same cards in the same order, with nothing entered
        private var layoutSection: some View {
            VStack(spacing: 0) {
                let items = placedItems
                let sections = TreatmentLayoutSection.sections(from: items)
                let firsts = Set(sections.compactMap(\.items.first))
                let lasts = Set(sections.compactMap(\.items.last))

                // One flat list, so that a part stays the same view when a drag takes it to another card
                ForEach(items) { item in
                    placedRow(item, startsCard: firsts.contains(item), endsCard: lasts.contains(item))
                        .padding(.top, firsts.contains(item) && item != items.first ? 8 : 0)
                }

                fixedRow.padding(.top, 8)
            }
            .padding(12)
            .overlay(
                RoundedRectangle(cornerRadius: 24)
                    .stroke(Color.gray.opacity(0.5), lineWidth: 2)
            )
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.dragSpace)) } action: { layoutFrame = $0 }
        }

        private func placedRow(_ item: TreatmentLayoutItem, startsCard: Bool, endsCard: Bool) -> some View {
            let shape = UnevenRoundedRectangle(
                topLeadingRadius: startsCard ? 10 : 0,
                bottomLeadingRadius: endsCard ? 10 : 0,
                bottomTrailingRadius: endsCard ? 10 : 0,
                topTrailingRadius: startsCard ? 10 : 0
            )

            return HStack(spacing: 4) {
                miniature(item)
                    .frame(maxWidth: .infinity)

                // Required parts have no button: they cannot be removed
                Button {
                    change { $0.remove(item) }
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .foregroundStyle(Color(UIColor.systemGray))
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .opacity(item.isRequired ? 0 : 1)
                .disabled(item.isRequired)
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            .frame(maxWidth: .infinity, minHeight: 36)
            .background(shape.fill(Color.chart))
            .overlay(shape.stroke(isPreviewing(item) ? Color.accentColor : Color.clear, lineWidth: 2))
            .overlay(alignment: .top) {
                if !startsCard { Divider().padding(.leading, 12) }
            }
            .contentShape(Rectangle())
            .onDrag { startDrag(item) } preview: { dragPreview(item) }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.dragSpace)) } action: { rowFrames[item] = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(item.displayName))
            .accessibilityValue(
                Text("Position \((placedItems.firstIndex(of: item) ?? 0) + 1) of \(placedItems.count)")
            )
            .accessibilityHint(item.isRequired ? Text("Always shown") : Text(verbatim: ""))
            .accessibilityAction(named: Text("Move up")) { withAnimation { state.moveUp(item) } }
            .accessibilityAction(named: Text("Move down")) { withAnimation { state.moveDown(item) } }
            .modifier(RemoveAccessibilityAction(isEnabled: !item.isRequired) { change { $0.remove(item) } })
        }

        /// What the part looks like on the treatment screen
        @ViewBuilder private func miniature(_ item: TreatmentLayoutItem) -> some View {
            switch item {
            case .chart:
                miniatureChart
            case .carbs:
                miniatureField(Text("Carbs"), unit: "g")
            case .fatAndProtein:
                HStack(spacing: 8) {
                    miniatureField(Text("Fat"), unit: "g")
                    Divider().frame(height: 20)
                    miniatureField(Text("Protein"), unit: "g")
                }
            case .time:
                HStack {
                    Image(systemName: "clock")
                    Spacer()
                    Text("Now").foregroundStyle(.secondary)
                }
            case .note:
                HStack {
                    Image(systemName: "square.and.pencil")
                    Spacer()
                    Text("Note...").foregroundStyle(.tertiary)
                }
            case .bolusModifiers:
                HStack(spacing: 12) {
                    if state.hasReducedBolus {
                        Label("Reduced Bolus", systemImage: "circle")
                    }
                    if state.hasSuperBolus {
                        Label("Super Bolus", systemImage: "circle")
                    }
                    Spacer(minLength: 0)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            case .recommendation:
                HStack {
                    Text("Recommendation")
                    Image(systemName: "info.circle").foregroundStyle(Color.accentColor)
                    Spacer()
                    Text(verbatim: "0 U")
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.gray.opacity(0.15)))
                }
            case .bolus:
                miniatureField(Text("Bolus"), unit: "U")
            case .mealTimeReminder:
                miniatureToggle(Text("Remind Me to Eat"))
            case .externalInsulin:
                miniatureToggle(Text("External Insulin"))
            }
        }

        private func miniatureField(_ title: Text, unit: String) -> some View {
            HStack {
                title
                Spacer()
                Text(verbatim: "0 \(unit)").foregroundStyle(.tertiary)
            }
        }

        private func miniatureToggle(_ title: Text) -> some View {
            HStack {
                title
                Spacer()
                Image(systemName: "square").foregroundStyle(.secondary)
            }
        }

        /// A drawing of the chart card, without any values
        private var miniatureChart: some View {
            VStack(spacing: 6) {
                HStack {
                    miniaturePill("syringe", color: .blue)
                    Spacer()
                    miniaturePill("fork.knife", color: .orange)
                    Spacer()
                    miniaturePill("arrow.right.circle", color: .gray)
                }
                Canvas { context, size in
                    for step in 0 ..< 40 {
                        let x = size.width * CGFloat(step) / 60
                        let y = size.height * (0.55 + 0.3 * sin(CGFloat(step) / 6))
                        context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 3, height: 3)), with: .color(.green))
                    }
                    var forecast = Path()
                    forecast.move(to: CGPoint(x: size.width * 2 / 3, y: size.height * 0.6))
                    forecast.addQuadCurve(
                        to: CGPoint(x: size.width, y: size.height * 0.7),
                        control: CGPoint(x: size.width * 0.8, y: size.height * 0.2)
                    )
                    context.stroke(forecast, with: .color(.blue.opacity(0.5)), lineWidth: 4)
                }
                .frame(height: 54)
            }
            .padding(.vertical, 8)
        }

        private func miniaturePill(_ systemImage: String, color: Color) -> some View {
            Image(systemName: systemImage)
                .foregroundStyle(color)
                .frame(width: 52, height: 20)
                .background(RoundedRectangle(cornerRadius: 6).fill(color.opacity(0.2)))
        }

        /// The treatment button, which cannot be moved
        private var fixedRow: some View {
            VStack(spacing: 4) {
                Text("Continue Without Treatment")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.6)))
                    .accessibilityHidden(true)

                Label("Warnings and the treatment button always come last", systemImage: "lock.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        private var explanation: some View {
            HStack(alignment: .top) {
                Image(systemName: "info.circle")
                Text(
                    "Drag a part to move it. Drag one up from Available Parts to add it, or drop it back there to remove it. A removed part still shows up when it holds a value, for example fat and protein from a meal preset."
                )
            }
            .foregroundStyle(.secondary)
            .font(.footnote)
            .padding(.horizontal)
        }

        // MARK: - Palette

        private var paletteSection: some View {
            VStack(alignment: .leading, spacing: 8) {
                Text(String(localized: "Available Parts").uppercased())
                    .foregroundStyle(.secondary)
                    .font(.footnote)

                if removedItems.isEmpty {
                    Text("Every part is in the layout.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
                    ForEach(removedItems) { item in
                        paletteTile(item)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.gray.opacity(isOverPalette ? 0.25 : 0.1))
            )
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.dragSpace)) } action: { paletteFrame = $0 }
        }

        private func paletteTile(_ item: TreatmentLayoutItem) -> some View {
            tile(item)
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "plus.circle.fill")
                        .foregroundStyle(Color.accentColor)
                        .padding(4)
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(isPreviewing(item) ? Color.accentColor : Color.clear, lineWidth: 2)
                )
                .contentShape(Rectangle())
                .onTapGesture { change { $0.placeLast(item) } }
                .onDrag { startDrag(item) } preview: { dragPreview(item) }
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(Text(item.displayName))
                .accessibilityHint(Text("Adds this part to the layout"))
                .accessibilityAction { change { $0.placeLast(item) } }
        }

        private func tile(_ item: TreatmentLayoutItem) -> some View {
            VStack(spacing: 6) {
                Image(systemName: item.systemImage).font(.title3)
                Text(item.displayName)
                    .font(.caption2)
                    .multilineTextAlignment(.center)
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 76)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.chart))
        }

        // MARK: - Dragging

        private func startDrag(_ item: TreatmentLayoutItem) -> NSItemProvider {
            draggedItem = item
            draft = nil
            return NSItemProvider(object: item.rawValue as NSString)
        }

        private func isPreviewing(_ item: TreatmentLayoutItem) -> Bool {
            draft != nil && draggedItem == item
        }

        /// Shows the layout with the dragged part where the finger is
        private func preview(at location: CGPoint) {
            guard let item = draggedItem else { return }
            var next = shownLayout
            let overPalette = location.y >= paletteFrame.minY

            if overPalette {
                // A required part cannot be removed, so it goes back to where it was
                if !next.remove(item) { next = state.layout }
            } else if location.y <= layoutFrame.maxY {
                let index = placedItems.filter { $0 != item && (rowFrames[$0]?.midY ?? 0) < location.y }.count
                next.move(item, to: index, available: state.available)
            }

            isOverPalette = overPalette && !item.isRequired
            guard next != shownLayout else { return }
            withAnimation(.easeInOut(duration: 0.2)) { draft = next }
        }

        private func endPreview() {
            isOverPalette = false
            withAnimation(.easeInOut(duration: 0.2)) { draft = nil }
        }

        private func commit(at location: CGPoint) {
            preview(at: location)
            if let draft { change { $0 = draft } }
            draft = nil
            draggedItem = nil
            isOverPalette = false
        }

        /// A placed part keeps its look while dragged, a removed one its tile
        @ViewBuilder private func dragPreview(_ item: TreatmentLayoutItem) -> some View {
            if state.removedItems.contains(item) {
                tile(item).frame(width: 110)
            } else {
                miniature(item)
                    .font(.footnote)
                    .padding(.horizontal, 12)
                    .frame(width: rowFrames[item]?.width ?? 300)
                    .frame(minHeight: 36)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.chart))
            }
        }
    }

    /// One target for the whole page, so that leaving the page is the only way to leave it
    private struct LayoutDropDelegate: DropDelegate {
        let isDragging: Bool
        let move: (CGPoint) -> Void
        let exit: () -> Void
        let drop: (CGPoint) -> Void

        func validateDrop(info _: DropInfo) -> Bool { isDragging }

        func dropUpdated(info: DropInfo) -> DropProposal? {
            move(info.location)
            return DropProposal(operation: .move)
        }

        func dropExited(info _: DropInfo) { exit() }

        func performDrop(info: DropInfo) -> Bool {
            drop(info.location)
            return true
        }
    }

    private struct RemoveAccessibilityAction: ViewModifier {
        let isEnabled: Bool
        let remove: () -> Void

        func body(content: Content) -> some View {
            if isEnabled {
                content.accessibilityAction(named: Text("Remove"), remove)
            } else {
                content
            }
        }
    }
}
