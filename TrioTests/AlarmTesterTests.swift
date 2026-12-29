import Foundation
import LoopKit
import Testing

@testable import Trio

@Suite("Trio Alerts: AlarmTester") struct AlarmTesterTests {
    /// Safety: a dismissed real glucose alarm snoozes its type. A test must not.
    @Test("Dismissing a test never snoozes a real alarm") func dismissalOnlyAcknowledges() {
        for type in GlucoseAlertType.allCases {
            let alert = AlarmTester.makeTestAlert(for: GlucoseAlert(type: type), units: .mgdL)
            #expect(BaseTrioAlertManager.dismissalSnoozeScope(for: alert.identifier) == .acknowledgeOnly)
        }
    }

    @Test("A test matches the real alert except for title and identifier") func matchesRealAlert() {
        for type in GlucoseAlertType.allCases {
            for overrides in [true, false] {
                for playsSound in [true, false] {
                    var alarm = GlucoseAlert(type: type)
                    alarm.overridesSilenceAndDND = overrides
                    alarm.playsSound = playsSound
                    let test = AlarmTester.makeTestAlert(for: alarm, units: .mgdL)
                    let real = GlucoseAlertCoordinator.makeAlert(
                        for: alarm,
                        identifier: Alert.Identifier(managerIdentifier: "Trio", alertIdentifier: "glucose.real"),
                        valueMgDL: alarm.glucoseLimitMgDL ?? alarm.thresholdMgDL,
                        units: .mgdL
                    )
                    #expect(test.interruptionLevel == real.interruptionLevel)
                    #expect(test.sound == real.sound)
                    #expect(test.trigger == real.trigger)
                    #expect(test.backgroundContent.body == real.backgroundContent.body)
                    #expect(test.backgroundContent.title != real.backgroundContent.title)
                    #expect(test.backgroundContent.title.contains(real.backgroundContent.title))
                }
            }
        }
    }

    @Test("Each test has its own identifier, so the repeat limit can't drop it") func uniqueIdentifiers() {
        let alarm = GlucoseAlert(type: .low)
        let first = AlarmTester.makeTestAlert(for: alarm, units: .mgdL)
        let second = AlarmTester.makeTestAlert(for: alarm, units: .mgdL)
        #expect(first.identifier != second.identifier)
        #expect(AlarmTester.isTest(alertIdentifier: first.identifier.alertIdentifier))
    }
}
