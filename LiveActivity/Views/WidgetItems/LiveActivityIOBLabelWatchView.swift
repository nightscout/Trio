import Foundation
import SwiftUI
import WidgetKit

struct LiveActivityIOBLabelWatchView: View {
    var context: ActivityViewContext<LiveActivityAttributes>
    var additionalState: LiveActivityAttributes.ContentAdditionalState

    private var bolusFormatter: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 1
        return formatter
    }

    var body: some View {
        (
            Text(bolusFormatter.string(from: additionalState.iob as NSNumber) ?? "--").fontWeight(.bold) +
                Text(" ") + Text(String(localized: "U", comment: "Insulin unit"))
        )
        .font(.callout)
        .foregroundStyle(context.isStale ? Color.secondary : Color("Insulin"))
        .strikethrough(context.isStale, pattern: .solid, color: .red.opacity(0.6))
        .minimumScaleFactor(0.5)
        .lineLimit(1)
    }
}
