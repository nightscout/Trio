import Foundation

/// A part of the treatment screen that the user can move.
///
/// The low glucose warning and the treatment button, which also shows the limits, are not parts:
/// they always come last and cannot be moved or removed.
enum TreatmentLayoutItem: String, CaseIterable, Identifiable, Codable, Hashable {
    case chart
    case carbs
    case fatAndProtein
    case time
    case note
    case bolusModifiers
    case recommendation
    case bolus
    case mealTimeReminder
    case externalInsulin

    /// Neighbors of the same group share one card on the treatment screen
    enum Group: String {
        case chart
        case meal
        case insulin
    }

    var id: String { rawValue }

    /// Required parts can be moved, but not removed: they show what a dose is based on.
    var isRequired: Bool {
        switch self {
        case .bolus,
             .carbs,
             .chart,
             .recommendation:
            return true
        case .bolusModifiers,
             .externalInsulin,
             .fatAndProtein,
             .mealTimeReminder,
             .note,
             .time:
            return false
        }
    }

    var group: Group {
        switch self {
        case .chart:
            return .chart
        case .carbs,
             .fatAndProtein,
             .note,
             .time:
            return .meal
        case .bolus,
             .bolusModifiers,
             .externalInsulin,
             .mealTimeReminder,
             .recommendation:
            return .insulin
        }
    }

    var displayName: String {
        switch self {
        case .chart: return String(localized: "Chart, IOB and COB", comment: "Treatment layout part")
        case .carbs: return String(localized: "Carbs", comment: "Treatment layout part")
        case .fatAndProtein: return String(localized: "Fat and Protein", comment: "Treatment layout part")
        case .time: return String(localized: "Time", comment: "Treatment layout part")
        case .note: return String(localized: "Note", comment: "Treatment layout part")
        case .bolusModifiers: return String(localized: "Reduced and Super Bolus", comment: "Treatment layout part")
        case .recommendation: return String(localized: "Recommendation", comment: "Treatment layout part")
        case .bolus: return String(localized: "Bolus", comment: "Treatment layout part")
        case .mealTimeReminder: return String(localized: "Remind Me to Eat", comment: "Treatment layout part")
        case .externalInsulin: return String(localized: "External Insulin", comment: "Treatment layout part")
        }
    }

    var systemImage: String {
        switch self {
        case .chart: return "chart.xyaxis.line"
        case .carbs: return "fork.knife"
        case .fatAndProtein: return "fish"
        case .time: return "clock"
        case .note: return "square.and.pencil"
        case .bolusModifiers: return "slider.horizontal.3"
        case .recommendation: return "plus.forwardslash.minus"
        case .bolus: return "syringe"
        case .mealTimeReminder: return "bell"
        case .externalInsulin: return "cross.vial"
        }
    }

    /// The parts whose feature is switched on. The others are neither shown nor offered,
    /// and keep their place for when the feature is switched on.
    static func available(in settings: TrioSettings) -> Set<TreatmentLayoutItem> {
        available(
            useFPUconversion: settings.useFPUconversion,
            hasBolusModifiers: settings.fattyMeals || settings.sweetMeals,
            mealTimeReminderEnabled: settings.mealTimeReminderEnabled
        )
    }

    static func available(
        useFPUconversion: Bool,
        hasBolusModifiers: Bool,
        mealTimeReminderEnabled: Bool
    ) -> Set<TreatmentLayoutItem> {
        var items = Set(allCases)
        if !useFPUconversion { items.remove(.fatAndProtein) }
        if !hasBolusModifiers { items.remove(.bolusModifiers) }
        if !mealTimeReminderEnabled { items.remove(.mealTimeReminder) }
        return items
    }
}

/// The order of the parts on the treatment screen, and which ones the user removed.
struct TreatmentLayout: Equatable {
    /// Every part exactly once, removed ones included, so a part comes back where it was
    private(set) var order: [TreatmentLayoutItem]
    private(set) var hidden: Set<TreatmentLayoutItem>

    static let `default` = TreatmentLayout(order: TreatmentLayoutItem.allCases, hidden: [])

    /// Repairs whatever it is given: duplicates are dropped, required parts are never hidden, and a
    /// missing part (one added in a later version of Trio) is put after the part it follows by default.
    init(order: [TreatmentLayoutItem], hidden: Set<TreatmentLayoutItem>) {
        var repaired: [TreatmentLayoutItem] = []
        for item in order where !repaired.contains(item) {
            repaired.append(item)
        }

        for (defaultIndex, item) in TreatmentLayoutItem.allCases.enumerated() where !repaired.contains(item) {
            let predecessor = defaultIndex > 0 ? TreatmentLayoutItem.allCases[defaultIndex - 1] : nil
            let index = predecessor.flatMap { repaired.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            repaired.insert(item, at: index)
        }

        self.order = repaired
        self.hidden = hidden.filter { !$0.isRequired }
    }

    // MARK: - Reading

    func placedItems(available: Set<TreatmentLayoutItem>) -> [TreatmentLayoutItem] {
        order.filter { available.contains($0) && !hidden.contains($0) }
    }

    func removedItems(available: Set<TreatmentLayoutItem>) -> [TreatmentLayoutItem] {
        TreatmentLayoutItem.allCases.filter { available.contains($0) && hidden.contains($0) }
    }

    /// The parts to show on the treatment screen.
    ///
    /// - Parameter holdingValue: parts with something entered. A removed one is shown all the same, last,
    ///   so nothing is ever logged that the user cannot see (a meal preset can fill in fat and protein).
    func visibleItems(
        available: Set<TreatmentLayoutItem>,
        holdingValue: Set<TreatmentLayoutItem>
    ) -> [TreatmentLayoutItem] {
        placedItems(available: available)
            + removedItems(available: available).filter { holdingValue.contains($0) }
    }

    // MARK: - Changing

    /// Puts `item` where `target` is; the parts in between move over by one.
    mutating func place(_ item: TreatmentLayoutItem, on target: TreatmentLayoutItem) {
        guard item != target,
              let itemIndex = order.firstIndex(of: item),
              let targetIndex = order.firstIndex(of: target)
        else { return }

        let isMovingDown = !hidden.contains(item) && itemIndex < targetIndex
        order.remove(at: itemIndex)
        let newTargetIndex = order.firstIndex(of: target) ?? order.endIndex
        order.insert(item, at: isMovingDown ? newTargetIndex + 1 : newTargetIndex)
        hidden.remove(item)
    }

    /// Puts `item` at `index` among the placed parts, after the last one if `index` is past the end
    mutating func move(_ item: TreatmentLayoutItem, to index: Int, available: Set<TreatmentLayoutItem>) {
        let placed = placedItems(available: available)
        if placed.indices.contains(index) {
            place(item, on: placed[index])
        } else if placed.last != item {
            placeLast(item)
        }
    }

    mutating func placeLast(_ item: TreatmentLayoutItem) {
        order.removeAll { $0 == item }
        order.append(item)
        hidden.remove(item)
    }

    /// - Returns: `false` for a required part, which stays
    @discardableResult mutating func remove(_ item: TreatmentLayoutItem) -> Bool {
        guard !item.isRequired else { return false }
        hidden.insert(item)
        return true
    }
}

extension TreatmentLayout: Codable {
    private enum CodingKeys: String, CodingKey {
        case order
        case hidden
    }

    /// Decodes names, not items, so a part this version does not know is skipped
    /// instead of failing the whole layout.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let order = try container.decode([String].self, forKey: .order)
        let hidden = try container.decodeIfPresent([String].self, forKey: .hidden) ?? []
        self.init(
            order: order.compactMap(TreatmentLayoutItem.init(rawValue:)),
            hidden: Set(hidden.compactMap(TreatmentLayoutItem.init(rawValue:)))
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(order.map(\.rawValue), forKey: .order)
        try container.encode(order.filter(hidden.contains).map(\.rawValue), forKey: .hidden)
    }
}

/// A card on the treatment screen: neighboring parts of the same group
struct TreatmentLayoutSection: Identifiable, Equatable {
    /// Group and occurrence, not the first part: the card stays the same view when its parts change
    let id: String
    let items: [TreatmentLayoutItem]

    static func sections(from items: [TreatmentLayoutItem]) -> [TreatmentLayoutSection] {
        var runs: [(group: TreatmentLayoutItem.Group, items: [TreatmentLayoutItem])] = []
        for item in items {
            if let last = runs.last, last.group == item.group {
                runs[runs.count - 1].items.append(item)
            } else {
                runs.append((item.group, [item]))
            }
        }

        var occurrences: [TreatmentLayoutItem.Group: Int] = [:]
        return runs.map { run in
            let occurrence = occurrences[run.group, default: 0]
            occurrences[run.group] = occurrence + 1
            return TreatmentLayoutSection(id: "\(run.group.rawValue)-\(occurrence)", items: run.items)
        }
    }
}
