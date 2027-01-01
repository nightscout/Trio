import SwiftUI

/// Drop-in test buttons for any `Form` or `List`:
///
///     AlarmTestSection(alarm: alarm)
///
/// Needs no other setup. All behavior lives in `AlarmTester`.
struct AlarmTestSection: View {
    private let alarm: GlucoseAlert

    @ObservedObject private var tester = AlarmTester.shared
    /// The test waiting for Start or Cancel in the pop-up.
    @State private var pendingTest: PendingTest?

    private enum PendingTest {
        case now
        case delayed
    }

    init(alarm: GlucoseAlert) {
        self.alarm = alarm
    }

    var body: some View {
        Section(
            header: Text("Test Alarm"),
            footer: footer
        ) {
            buttons
                // As tall as the taller button, so both match when one label wraps.
                .fixedSize(horizontal: false, vertical: true)
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
        }
        .listRowBackground(Color.chart)
    }

    @ViewBuilder private var buttons: some View {
        switch tester.phase {
        case .idle:
            HStack(spacing: 12) {
                Button { pendingTest = .now } label: {
                    buttonLabel("Test Now", systemImage: "bell.and.waves.left.and.right")
                }
                .alert("Test Your Focus Settings", isPresented: isPending(.now)) {
                    Button("Cancel", role: .cancel) {}
                    Button("Start") { tester.testNow(alarm) }
                } message: {
                    Text(
                        "A Focus can silence alarms. Repeat this test with every Focus you use, such as Do Not Disturb, Sleep and Driving. Turn one on, then tap Start."
                    )
                }
                Button { pendingTest = .delayed } label: {
                    buttonLabel("Test in \(AlarmTester.delaySeconds) Seconds", systemImage: "lock.iphone")
                }
                .alert("Test Your Focus Settings", isPresented: isPending(.delayed)) {
                    Button("Cancel", role: .cancel) {}
                    Button("Start") { tester.testAfterDelay(alarm) }
                } message: {
                    Text(
                        "A Focus can silence alarms. Repeat this test with every Focus you use, such as Do Not Disturb, Sleep and Driving. Turn one on, tap Start, then lock your phone. The alarm fires after \(AlarmTester.delaySeconds) seconds."
                    )
                }
            }
            .tint(.accentColor)
            .disabled(tester.blockReason(for: alarm) != nil)
        case let .countdown(secondsLeft):
            Button { tester.stop() } label: {
                buttonLabel("Cancel Test (\(secondsLeft))", systemImage: "xmark.circle")
            }
            .tint(.orange)
        case .active:
            Button { tester.stop() } label: {
                buttonLabel("Stop Test", systemImage: "stop.circle")
            }
            .tint(.red)
        }
    }

    /// Icon above text, filling the width it is given, so side-by-side buttons match in size.
    private func buttonLabel(_ title: LocalizedStringKey, systemImage: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.title2)
                .frame(height: 28)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.vertical, 6)
    }

    private func isPending(_ test: PendingTest) -> Binding<Bool> {
        Binding(
            get: { pendingTest == test },
            set: { if !$0 { pendingTest = nil } }
        )
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let reason = tester.blockReason(for: alarm) {
                Text(reason).foregroundStyle(.orange)
            }
            let warnings = tester.realAlarmWarnings(for: alarm)
            if !warnings.isEmpty {
                Text("The real alarm would not sound right now:").foregroundStyle(.orange)
                ForEach(warnings, id: \.self) { warning in
                    Text(verbatim: "• \(warning)").foregroundStyle(.orange)
                }
            }
            Text(
                "Uses the sound and settings shown here. For the delayed test, lock your phone before it fires. Dismissing a test does not snooze real alarms."
            )
        }
    }
}
