import SwiftUI

extension TreatmentLayoutConfig {
    final class StateModel: BaseStateModel<Provider> {
        @Published var layout: TreatmentLayout = .default
        @Published private(set) var available: Set<TreatmentLayoutItem> = []

        var placedItems: [TreatmentLayoutItem] { layout.placedItems(available: available) }
        var removedItems: [TreatmentLayoutItem] { layout.removedItems(available: available) }

        override func subscribe() {
            available = TreatmentLayoutItem.available(in: settingsManager.settings)
            subscribeSetting(\.treatmentLayout, on: $layout) { layout = $0 }
        }

        func moveUp(_ item: TreatmentLayoutItem) {
            guard let index = placedItems.firstIndex(of: item), index > 0 else { return }
            let previous = placedItems[index - 1]
            layout.place(item, on: previous)
        }

        func moveDown(_ item: TreatmentLayoutItem) {
            guard let index = placedItems.firstIndex(of: item), index < placedItems.count - 1 else { return }
            let next = placedItems[index + 1]
            layout.place(item, on: next)
        }
    }
}
