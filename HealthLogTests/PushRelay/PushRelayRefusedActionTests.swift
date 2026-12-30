@testable import HealthLog
import Testing
import UserNotifications

/// The row on Today after an action in a notification was not carried out.
@Suite("Refused notification action")
@MainActor
struct PushRelayRefusedActionTests {
    @Test(
        "one row of the ask card with a title, a line and one labelled button",
        arguments: [RefusedNotificationAction.dose, .snooze, .other]
    )
    func row(action: RefusedNotificationAction) throws {
        let ask = PushRelayRefusedActionCard.ask(action)
        #expect(!ask.title.isEmpty && !ask.title.hasPrefix("pushRelay."))
        #expect(ask.body?.isEmpty == false && ask.body?.hasPrefix("pushRelay.") == false)
        #expect(ask.actions.count == 1)
        // The label must resolve: an unknown key falls back to another verb.
        // A dose is opened, the rest is only acknowledged.
        let key = action == .dose ? "daily.action.open" : "daily.action.ok"
        #expect(try #require(ask.primaryAction).labelKey == key)
        #expect(!TodayHeroCopy.actionLabel(key).hasPrefix("daily."))
        #expect(ask.secondaryAction == nil)
        #expect(!TodayAsksPresentation.isSafety(ask))
    }

    @Test("a dose not entered, a reminder not postponed and anything else are three titles")
    func titles() {
        let asks = [RefusedNotificationAction.dose, .snooze, .other].map(PushRelayRefusedActionCard.ask)
        #expect(Set(asks.map(\.title)).count == 3)
        // "Later" wanted no entry but a second reminder, and none will come.
        #expect(asks[0].body != asks[1].body)
    }

    @Test("taken and skipped are about the dose, later about the reminder; opening and swiping away asked for nothing")
    func actions() {
        for id in [NotificationService.actionMedicationTaken, NotificationService.actionMedicationSkipped] {
            #expect(NotificationService.refusedAction(for: id) == .dose)
        }
        for id in [NotificationService.actionMedicationSnooze, NotificationService.actionMoodSnooze] {
            #expect(NotificationService.refusedAction(for: id) == .snooze)
        }
        #expect(NotificationService.refusedAction(for: NotificationService.actionMoodLogNow) == .other)
        #expect(NotificationService.refusedAction(for: UNNotificationDefaultActionIdentifier) == nil)
        #expect(NotificationService.refusedAction(for: UNNotificationDismissActionIdentifier) == nil)
    }
}
