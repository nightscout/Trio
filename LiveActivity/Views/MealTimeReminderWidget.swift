import ActivityKit
import SwiftUI
import WidgetKit

import AlarmKit

/// Renders the meal-time reminder countdown on the Lock Screen and in the Dynamic Island, driven by an
/// AlarmKit `AlarmAttributes<MealTimeReminderMetadata>` alarm.
@available(iOS 26.0, *) struct MealTimeReminderWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AlarmAttributes<MealTimeReminderMetadata>.self) { context in
            MealTimeReminderLockScreenView(context: context)
                .padding()
                .activityBackgroundTint(Color.black.opacity(0.55))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "fork.knife")
                        .foregroundStyle(context.attributes.tintColor)
                        .font(.title2)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    MealTimeReminderCountdownText(context: context)
                        .font(.title2.monospacedDigit())
                        .foregroundStyle(context.attributes.tintColor)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.mealSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } compactLeading: {
                Image(systemName: "fork.knife")
                    .foregroundStyle(context.attributes.tintColor)
            } compactTrailing: {
                #if compiler(>=6.4)
                    if #available(iOS 27.0, *) {
                        MealTimeReminderLimitedWidthTrailing(context: context)
                    } else {
                        MealTimeReminderCompactCountdown(context: context)
                    }
                #else
                    MealTimeReminderCompactCountdown(context: context)
                #endif
            } minimal: {
                Image(systemName: "fork.knife")
                    .foregroundStyle(context.attributes.tintColor)
            }
            .keylineTint(context.attributes.tintColor)
        }
    }
}

// MARK: - Lock Screen

@available(iOS 26.0, *) private struct MealTimeReminderLockScreenView: View {
    let context: ActivityViewContext<AlarmAttributes<MealTimeReminderMetadata>>

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "fork.knife")
                .font(.title)
                .foregroundStyle(context.attributes.tintColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(context.isAlerting ? "Time to eat" : "Meal-Time Reminder")
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                if !context.mealSummary.isEmpty {
                    Text(context.mealSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            MealTimeReminderCountdownText(context: context)
                .font(.title.monospacedDigit())
                .foregroundStyle(context.attributes.tintColor)
        }
    }
}

// MARK: - Countdown

@available(iOS 26.0, *) private struct MealTimeReminderCompactCountdown: View {
    let context: ActivityViewContext<AlarmAttributes<MealTimeReminderMetadata>>

    var body: some View {
        MealTimeReminderCountdownText(context: context)
            .monospacedDigit()
            .foregroundStyle(context.attributes.tintColor)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .frame(maxWidth: 44)
    }
}

#if compiler(>=6.4)
    @available(iOS 27.0, *) private struct MealTimeReminderLimitedWidthTrailing: View {
        let context: ActivityViewContext<AlarmAttributes<MealTimeReminderMetadata>>
        @Environment(\.isDynamicIslandLimitedInWidth) private var isLimitedInWidth

        var body: some View {
            if isLimitedInWidth, case let .countdown(countdown) = context.state.mode {
                let start = countdown.fireDate.addingTimeInterval(-countdown.totalCountdownDuration)
                ProgressView(timerInterval: start ... countdown.fireDate, countsDown: true) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .progressViewStyle(.circular)
                .tint(context.attributes.tintColor)
                .frame(width: 24, height: 24)
            } else {
                MealTimeReminderCompactCountdown(context: context)
            }
        }
    }
#endif

@available(iOS 26.0, *) private struct MealTimeReminderCountdownText: View {
    let context: ActivityViewContext<AlarmAttributes<MealTimeReminderMetadata>>

    var body: some View {
        switch context.state.mode {
        case let .countdown(countdown):
            // A late render can arrive after the fire date; `max` keeps the range valid.
            Text(timerInterval: Date.now ... max(Date.now, countdown.fireDate), countsDown: true)
                .multilineTextAlignment(.trailing)
        case .paused:
            Text("Paused")
        case .alert:
            Text("Now")
        }
    }
}

// MARK: - Helpers

@available(iOS 26.0, *)
private extension ActivityViewContext<AlarmAttributes<MealTimeReminderMetadata>> {
    var isAlerting: Bool {
        if case .alert = state.mode { return true }
        return false
    }

    var mealSummary: String {
        guard let metadata = attributes.metadata else { return "" }
        return MealTimeReminderSummary.compact(carbs: metadata.carbs, bolusAmount: metadata.bolusAmount)
    }
}
