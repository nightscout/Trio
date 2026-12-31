import SwiftUI
import Swinject
import UniformTypeIdentifiers

extension TreatmentLayoutConfig {
    /// Drag a part to move it, drag one up from the list below to add it, drop it back on that list to remove
    /// it. The other parts move out of the way while dragging, as widgets do on the home screen.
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

        private var layoutSection: some View {
            VStack(spacing: 8) {
                ForEach(placedItems) { item in
                    placedRow(item)
                }

                fixedRow
            }
            .padding(10)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(style: StrokeStyle(lineWidth: 2, dash: [5]))
                    .foregroundColor(.gray)
            )
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.dragSpace)) } action: { layoutFrame = $0 }
        }

        private func placedRow(_ item: TreatmentLayoutItem) -> some View {
            row(item, highlighted: isPreviewing(item)) {
                if item.isRequired {
                    Image(systemName: "lock.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Button {
                        change { $0.remove(item) }
                    } label: {
                        Image(systemName: "trash").foregroundStyle(Color(UIColor.systemGray))
                    }
                    .buttonStyle(.borderless)
                }
            }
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

        /// What cannot be moved
        private var fixedRow: some View {
            HStack(spacing: 12) {
                Image(systemName: "lock.fill").font(.footnote)
                Text("Warnings and the treatment button always come last")
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44)
            .accessibilityElement(children: .combine)
        }

        private var explanation: some View {
            HStack(alignment: .top) {
                Image(systemName: "info.circle")
                Text(
                    "Drag a part to move it. Drag one up from Available Parts to add it, or drop it back onto the list to remove it. A removed part still shows up when it holds a value, for example fat and protein from a meal preset."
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

                ForEach(removedItems) { item in
                    paletteRow(item)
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

        private func paletteRow(_ item: TreatmentLayoutItem) -> some View {
            row(item, highlighted: isPreviewing(item)) {
                Image(systemName: "plus").foregroundStyle(Color.accentColor)
            }
            .onTapGesture { change { $0.placeLast(item) } }
            .onDrag { startDrag(item) } preview: { dragPreview(item) }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(Text(item.displayName))
            .accessibilityHint(Text("Adds this part to the layout"))
            .accessibilityAction { change { $0.placeLast(item) } }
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

        // MARK: - Rows

        private func row(
            _ item: TreatmentLayoutItem,
            highlighted: Bool = false,
            @ViewBuilder trailing: () -> some View
        ) -> some View {
            HStack(spacing: 12) {
                Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                Image(systemName: item.systemImage).frame(width: 24)
                Text(item.displayName)
                Spacer(minLength: 0)
                trailing()
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.chart))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(highlighted ? Color.accentColor : Color.gray.opacity(0.4), lineWidth: highlighted ? 2 : 1)
            )
            .contentShape(Rectangle())
        }

        private func dragPreview(_ item: TreatmentLayoutItem) -> some View {
            Label(item.displayName, systemImage: item.systemImage)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.chart))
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
