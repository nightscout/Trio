import SwiftUI
import Swinject

extension TreatmentLayoutConfig {
    /// Same way of working as the Live Activity's Widget Configuration: drag a part to move it, drag one
    /// up from the list below to add it, drop it back on that list to remove it.
    struct RootView: BaseView {
        let resolver: Resolver

        @StateObject var state = StateModel()

        @State private var targetedItem: TreatmentLayoutItem?
        @State private var isEndTargeted = false
        @State private var isPaletteTargeted = false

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
                ForEach(state.placedItems) { item in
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
        }

        private func placedRow(_ item: TreatmentLayoutItem) -> some View {
            row(item, highlighted: targetedItem == item) {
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
            .draggable(item) { dragPreview(item) }
            .dropDestination(for: TreatmentLayoutItem.self) { dropped, _ in
                targetedItem = nil
                guard let dropped = dropped.first, dropped != item else { return false }
                change { $0.place(dropped, on: item) }
                return true
            } isTargeted: { hovering in
                if hovering {
                    targetedItem = item
                } else if targetedItem == item {
                    targetedItem = nil
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(item.displayName))
            .accessibilityValue(
                Text("Position \((state.placedItems.firstIndex(of: item) ?? 0) + 1) of \(state.placedItems.count)")
            )
            .accessibilityHint(item.isRequired ? Text("Always shown") : Text(verbatim: ""))
            .accessibilityAction(named: Text("Move up")) { withAnimation { state.moveUp(item) } }
            .accessibilityAction(named: Text("Move down")) { withAnimation { state.moveDown(item) } }
            .modifier(RemoveAccessibilityAction(isEnabled: !item.isRequired) { change { $0.remove(item) } })
        }

        /// What cannot be moved. Dropping a part here puts it last.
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
            .contentShape(Rectangle())
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(isEndTargeted ? Color.accentColor : Color.clear, lineWidth: 2)
            )
            .dropDestination(for: TreatmentLayoutItem.self) { dropped, _ in
                isEndTargeted = false
                guard let dropped = dropped.first else { return false }
                change { $0.placeLast(dropped) }
                return true
            } isTargeted: { isEndTargeted = $0 }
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

                if state.removedItems.isEmpty {
                    Text("Every part is in the layout.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }

                ForEach(state.removedItems) { item in
                    paletteRow(item)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.gray.opacity(isPaletteTargeted ? 0.25 : 0.1))
            )
            .dropDestination(for: TreatmentLayoutItem.self) { dropped, _ in
                isPaletteTargeted = false
                guard let dropped = dropped.first, !dropped.isRequired else { return false }
                change { $0.remove(dropped) }
                return true
            } isTargeted: { isPaletteTargeted = $0 }
        }

        private func paletteRow(_ item: TreatmentLayoutItem) -> some View {
            row(item) {
                Image(systemName: "plus").foregroundStyle(Color.accentColor)
            }
            .onTapGesture { change { $0.placeLast(item) } }
            .draggable(item) { dragPreview(item) }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(Text(item.displayName))
            .accessibilityHint(Text("Adds this part to the layout"))
            .accessibilityAction { change { $0.placeLast(item) } }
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
