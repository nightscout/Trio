import SwiftUI

struct TherapySettingEditorView: View {
    @Binding var items: [TherapySettingItem]
    var unit: TherapySettingUnit
    var timeOptions: [TimeInterval]
    var valueOptions: [Decimal]
    var validateOnDelete: (() -> Void)?
    var onItemAdded: (() -> Void)?

    private let basalFormatter: NumberFormatter = {
        let numberFormatter = NumberFormatter()
        numberFormatter.maximumFractionDigits = 3
        numberFormatter.minimumFractionDigits = 2
        return numberFormatter
    }()

    @State private var selectedItemID: UUID?
    @Namespace var bottomID

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                HStack {
                    Text("Entries").bold()
                        .padding([.top, .bottom], 10)
                        .padding(.leading, 20)
                    Spacer()
                    Button {
                        // Prepare and add new entry
                        let newTime = nextFreeTime()
                        let newValue = items.last?.value ?? 1.0
                        items.append(TherapySettingItem(time: newTime, value: newValue))

                        // Reset selected item to close picker
                        selectedItemID = nil

                        // Sort items, in case user has changed time of one item, then taps 'Add'
                        sortTherapyItems()

                        // scroll to bottom when adding a new item
                        withAnimation {
                            proxy.scrollTo(bottomID)
                        }

                        // Notify parent view to scroll
                        onItemAdded?()
                    } label: {
                        HStack {
                            Image(systemName: "plus.circle.fill")
                            Text("Add")
                        }.foregroundColor(cannotAddMoreEntries ? .secondary : .accentColor)
                            .padding([.top, .bottom], 10)
                            .padding(.trailing, 20)
                    }
                    .disabled(cannotAddMoreEntries)
                }
                .background(Color.chart.opacity(0.65))
                .padding(.bottom, -10)

                List {
                    ForEach(items) { item in
                        VStack(spacing: 0) {
                            Button {
                                selectedItemID = selectedItemID == item.id ? nil : item.id
                                sortTherapyItems()
                            } label: {
                                HStack {
                                    HStack {
                                        Text(displayText(for: unit, decimalValue: item.value))
                                            .foregroundStyle(
                                                selectedItemID == item.id ? Color.accentColor : Color
                                                    .primary
                                            )
                                        Text(unit.displayName)
                                            .foregroundStyle(Color.secondary)
                                    }

                                    Spacer()

                                    HStack {
                                        Text("starts at").foregroundStyle(Color.secondary)
                                        let timeIndex = timeOptions.firstIndex { abs($0 - item.time) < 1 } ?? 0
                                        let time = timeOptions[timeIndex]
                                        let date = Date(minuteOfDay: Int(time) / 60)
                                        let timeString = date.formatted(.timeOfDay)
                                        Text(timeString)
                                            .foregroundStyle(selectedItemID == item.id ? Color.accentColor : Color.primary)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(entryAccessibilityLabel(for: item, unit: unit)))
                            .accessibilityHint(Text(
                                "Opens a picker to edit this entry",
                                comment: "Accessibility hint for a schedule entry"
                            ))
                            .accessibilityAction(named: Text("Delete")) {
                                deleteItem(with: item.id)
                            }

                            if selectedItemID == item.id, let itemBinding = binding(for: item.id) {
                                timeValuePickerRow(
                                    item: itemBinding,
                                    timeOptions: timeOptions,
                                    valueOptions: valueOptions,
                                    unit: unit
                                )
                                .transition(.slide)
                            }
                        }
                        .contextMenu {
                            if items.count > 1 {
                                Button(role: .destructive) {
                                    deleteItem(with: item.id)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                .tint(.red)
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            if items.count > 1 {
                                Button(role: .destructive) {
                                    deleteItem(with: item.id)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                .tint(.red)
                            }
                        }
                    }
                    .listRowBackground(Color.chart.opacity(0.65))

                    Rectangle().fill(Color.chart.opacity(0.65)).frame(height: 10)
                        .clipShape(
                            .rect(
                                topLeadingRadius: 0,
                                bottomLeadingRadius: 10,
                                bottomTrailingRadius: 10,
                                topTrailingRadius: 0
                            )
                        )
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: -22, leading: 0, bottom: 0, trailing: 0))
                        .listRowSeparator(.hidden)
                }
                .id(bottomID)
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                // 55 for header row, item counts x 45 for every entry row + 230 for a visible picker row
                .frame(height: 55 + CGFloat(items.count) * 45 + (items.contains(where: { $0.id == selectedItemID }) ? 230 : 0))
                .onAppear {
                    // ensure picker is closed when view appears
                    selectedItemID = nil
                    // sorts items
                    validateTherapySettingItems()
                }
                .onDisappear {
                    // ensure picker is closed when view appears
                    selectedItemID = nil
                    // sorts items
                    validateTherapySettingItems()
                }
                .onChange(of: items, { _, _ in
                    validateTherapySettingItems()
                })
            }
        }
    }

    /// Binding to the entry with `id`, resolved on every access so a removed entry cannot trap on a stale index.
    private func binding(for id: UUID) -> Binding<TherapySettingItem>? {
        guard items.contains(where: { $0.id == id }) else { return nil }

        return Binding(
            get: { items.first(where: { $0.id == id }) ?? TherapySettingItem(time: 0, value: 0) },
            set: { newItem in
                guard let index = items.firstIndex(where: { $0.id == id }) else { return }
                items[index] = newItem
            }
        )
    }

    /// Removes the entry with `id`, resolving its index at call time; the last remaining entry is kept.
    private func deleteItem(with id: UUID) {
        guard items.count > 1, let index = items.firstIndex(where: { $0.id == id }) else { return }
        items.remove(at: index)
        selectedItemID = nil
        validateTherapySettingItems()
    }

    @ViewBuilder private func timeValuePickerRow(
        item: Binding<TherapySettingItem>,
        timeOptions: [TimeInterval],
        valueOptions: [Decimal],
        unit: TherapySettingUnit
    ) -> some View {
        // Compute unavailable times (already taken by other entries)
        let takenTimes = Set(items.filter { $0.id != item.wrappedValue.id }.map(\.time))
        // Allow current selection even if it’s in the set of taken times.
        let availableTimes = timeOptions.filter { $0 == item.wrappedValue.time || !takenTimes.contains($0) }
        // Determine if this is first item in list (which is locked to 00:00)
        var isFirstItem: Bool {
            items.first == item.wrappedValue
        }

        VStack(spacing: 8) {
            HStack {
                Picker("Value", selection: Binding(
                    get: { Double(item.wrappedValue.value) },
                    set: {
                        item.wrappedValue.value = Decimal($0)
                    }
                )) {
                    ForEach(valueOptions, id: \.self) { value in
                        Text(displayText(for: unit, decimalValue: value) + " " + unit.displayName).tag(Double(value))
                    }
                }
                .frame(maxWidth: .infinity)
                .clipped()

                Picker("Time", selection: Binding(
                    get: { item.wrappedValue.time },
                    set: { newTime in
                        // Only update if new time is either not taken, or it is the current value
                        if newTime == item.wrappedValue.time || !takenTimes.contains(newTime) {
                            item.wrappedValue.time = newTime
                            validateTherapySettingItems()
                        }
                    }
                )) {
                    ForEach(availableTimes, id: \.self) { time in
                        Text(Date(minuteOfDay: Int(time) / 60).formatted(.timeOfDay))
                            .tag(time)
                            .foregroundStyle(item.wrappedValue.time != 0 ? Color.primary : Color.secondary)
                    }
                }
                // Lock time picker if first item and make it slightly opague
                .opacity(isFirstItem ? 0.5 : 1)
                .disabled(isFirstItem)
                .frame(maxWidth: .infinity)
                .clipped()
            }
            .pickerStyle(.wheel)
        }
        .padding(.vertical, 8)
    }

    /// The first start time no entry holds.
    ///
    /// Half an hour past the last entry is a time an hourly pump has no
    /// slot for: its row drew midnight, and the value it saved fell back on
    /// the hour the last entry already held, which made a pair of entries
    /// at one time out of a single tap.
    private func nextFreeTime() -> TimeInterval {
        let taken = items.map(\.time)
        let free = timeOptions.first { slot in !taken.contains { abs($0 - slot) < 1 } }
        return free ?? timeOptions.last ?? 0
    }

    /// True once the schedule holds one entry per slot the pump offers, or
    /// once the last entry sits on the last of them.
    ///
    /// A half-hourly grid has 48 slots and ends at 23:30; an hourly one has
    /// 24 and ends at 23:00. Counting to 48 and to 23:30 whatever the pump
    /// offers left Add on with no slot behind it.
    private var cannotAddMoreEntries: Bool {
        if items.count >= timeOptions.count {
            return true
        }
        if let lastTime = items.last?.time, let lastSlot = timeOptions.last, lastTime >= lastSlot {
            return true
        }
        return false
    }

    private func sortTherapyItems() {
        Task { @MainActor in
            withAnimation {
                items = items.sorted { $0.time < $1.time }
            }
        }
    }

    private func validateTherapySettingItems() {
        // Store the time value of the currently selected item (if any)
        let selectedTime = selectedItemID.flatMap { id in
            items.first(where: { $0.id == id })?.time
        }

        // validates therapy items (i.e. parsed therapy settings into wrapper class)
        var newItems = Array(Set(items)).sorted { $0.time < $1.time }
        if !newItems.isEmpty {
            var first = newItems[0]
            if first.time != 0 {
                first.time = 0
            }
            newItems[0] = first
        }

        // keep IDs stable so in-flight row actions cannot reference a removed entry
        items = newItems

        // Restore selection by time value, if the selected item is gone
        if !items.contains(where: { $0.id == selectedItemID }) {
            selectedItemID = selectedTime.flatMap { time in items.first(where: { $0.time == time })?.id }
        }

        // validates underlying "raw" therapy setting (i.e. item of type basal, target, isf, carb ratio)
        validateOnDelete?()
    }

    private func displayText(for unit: TherapySettingUnit, decimalValue: Decimal) -> String {
        switch unit {
        case .mmolL,
             .mmolLPerUnit:
            return decimalValue.formatted(for: .mmolL)
        case .mgdL,
             .mgdLPerUnit:
            return decimalValue.formatted(for: .mgdL)
        case .unitPerHour:
            return basalFormatter.string(from: decimalValue as NSNumber) ?? ""
        case .gramPerUnit:
            return decimalValue.description
        }
    }

    /// One spoken string per schedule entry, e.g. "1.2 U/hr, starts at 6:00 AM".
    private func entryAccessibilityLabel(for item: TherapySettingItem, unit: TherapySettingUnit) -> String {
        let timeString = Date(minuteOfDay: Int(item.time) / 60).formatted(.timeOfDay)
        return "\(displayText(for: unit, decimalValue: item.value)) \(unit.spokenName), " +
            String(localized: "starts at", comment: "Accessibility: schedule entry start time") + " \(timeString)"
    }
}

struct TherapySettingItem: Identifiable, Equatable, Hashable {
    var id = UUID()
    var time: TimeInterval = 0 // seconds since start of day
    var value: Decimal = 0

    init(time: TimeInterval, value: Decimal) {
        self.time = time
        self.value = value
    }

    static func == (lhs: TherapySettingItem, rhs: TherapySettingItem) -> Bool {
        lhs.time == rhs.time && lhs.value == rhs.value
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(time)
        hasher.combine(value)
    }
}

/// Convenience extension to ease copying of existing `TherapySettingItem`s
extension TherapySettingItem {
    init(copying item: TherapySettingItem, newID: Bool = false) {
        id = newID ? UUID() : item.id
        time = item.time
        value = item.value
    }
}

enum TherapySettingUnit: String, CaseIterable {
    case mmolLPerUnit
    case mgdLPerUnit
    case unitPerHour
    case gramPerUnit
    case mmolL
    case mgdL

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .mmolLPerUnit:
            return String(localized: "mmol/L/U")
        case .mgdLPerUnit:
            return String(localized: "mg/dL/U")
        case .unitPerHour:
            return String(localized: "U/hr")
        case .gramPerUnit:
            return String(localized: "g/U")
        case .mmolL:
            return "mmol/L"
        case .mgdL:
            return "mg/dL"
        }
    }

    /// Fully spoken unit for VoiceOver. Localizable per case (so translations stay correct)
    /// and grammatical — the denominator "unit" is singular, unlike the tokenized speller,
    /// which is fed English keys and would pass translated abbreviations through unchanged.
    var spokenName: String {
        switch self {
        case .mmolLPerUnit:
            return String(localized: "millimoles per liter per unit", comment: "Accessibility: spoken unit")
        case .mgdLPerUnit:
            return String(localized: "milligrams per deciliter per unit", comment: "Accessibility: spoken unit")
        case .unitPerHour:
            return String(localized: "units per hour", comment: "Accessibility: spoken unit")
        case .gramPerUnit:
            return String(localized: "grams per unit", comment: "Accessibility: spoken unit")
        case .mmolL:
            return String(localized: "millimoles per liter", comment: "Accessibility: spoken unit")
        case .mgdL:
            return String(localized: "milligrams per deciliter", comment: "Accessibility: spoken unit")
        }
    }
}

#Preview {
    @Previewable @State var previewItems = [
        TherapySettingItem(time: 0, value: 1.0),
        TherapySettingItem(time: 1800, value: 1.2)
    ]

    TherapySettingEditorView(
        items: $previewItems,
        unit: .unitPerHour,
        timeOptions: stride(from: 0.0, to: 1.days.timeInterval, by: 30.minutes.timeInterval).map { $0 },
        valueOptions: stride(from: 0.0, through: 10.0, by: 0.05).map { Decimal(round(100 * $0) / 100) },
        onItemAdded: nil
    )
}
