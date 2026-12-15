import Foundation
import LoopKit
import Testing

@testable import Trio

@Suite("Trio Alerts: AlarmKit alarm text") struct CriticalAlertAlarmTitleTests {
    private func content(_ title: String, _ body: String) -> Alert.Content {
        Alert.Content(title: title, body: body, acknowledgeActionButtonLabel: "OK")
    }

    @Test("The alarm carries the notification's title and body") func titleAndBody() {
        let text = CriticalAlertAlarmScheduler.alarmTitle(for: content("Pump Alarm", "Occlusion"))
        #expect(text == "Pump Alarm\nOcclusion")
    }

    @Test("Title and body are kept exactly as the notification has them") func verbatim() {
        let body = "Cartridge Error (CARTRIDGE_ERROR_MALFUNCTION). Replace the cartridge."
        let text = CriticalAlertAlarmScheduler.alarmTitle(for: content("Pump Malfunction", body))
        #expect(text == "Pump Malfunction\n\(body)")
    }

    @Test("An empty body leaves the title alone") func emptyBody() {
        #expect(CriticalAlertAlarmScheduler.alarmTitle(for: content("Urgent Low", "")) == "Urgent Low")
        #expect(CriticalAlertAlarmScheduler.alarmTitle(for: content("Urgent Low", "  \n")) == "Urgent Low")
    }

    @Test("A body that repeats the title is not shown twice") func repeatedBody() {
        #expect(CriticalAlertAlarmScheduler.alarmTitle(for: content("Not Looping", "Not Looping")) == "Not Looping")
    }

    @Test("An empty title gives the body") func emptyTitle() {
        #expect(CriticalAlertAlarmScheduler.alarmTitle(for: content("", "Occlusion")) == "Occlusion")
    }
}
