import SwiftUI
import WidgetKit

@main struct LiveActivityBundle: WidgetBundle {
    var body: some Widget {
        LiveActivity()
        if #available(iOS 26.0, *) {
            MealTimeReminderWidget()
        }
    }
}
