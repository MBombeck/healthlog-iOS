import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// **#364 — watch and iPhone name the same next dose for the same data.**
/// The phone widget drops a dose whose time is over; the watch kept a missed
/// morning dose as "next" all day.
@Suite("Watch next dose matches the phone widget (#364)")
struct WatchNextDoseMatchesWidgetTests {
    private let calendar = Calendar.current

    private func date(_ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: hour, minute: minute))!
    }

    private func med(_ id: String, hours: [Int], grace: Int? = nil, reminders: Bool = true) -> Medication {
        Medication(
            id: id,
            name: id.uppercased(),
            dose: "1",
            schedule: MedicationSchedule(entries: [ScheduleEntry(
                cadence: .daily,
                timesOfDay: hours.map { TimeOfDay(hour: $0, minute: 0) },
                reminderGraceMinutes: grace,
                windowStart: TimeOfDay(hour: hours[0], minute: 0)
            )]),
            notificationsEnabled: reminders,
            active: true
        )
    }

    private func row(
        _ med: String, _ hour: Int, _ status: IntakeStatus = .pending, snoozedUntil: Date? = nil
    ) -> MedicationIntake {
        MedicationIntake(
            id: "\(med)-\(hour)", medicationId: med, scheduledAt: date(hour), status: status, snoozedUntil: snoozedUntil
        )
    }

    private func watch(_ meds: [Medication], _ rows: [MedicationIntake], at now: Date) -> WatchSnapshot {
        WatchSnapshot.make(
            medications: meds, derivedIntakes: rows, recentMoods: [], signedIn: true,
            serverDoseState: false, now: now, calendar: calendar
        )
    }

    @Test("whenever the phone widget names a dose, the watch names the same one", arguments: 0 ... 23)
    func sameDoseEveryHour(hour: Int) {
        let meds = [med("a", hours: [8, 20], grace: 90), med("b", hours: [9]), med("quiet", hours: [7, 19], reminders: false)]
        let rows = [row("a", 8), row("a", 20), row("b", 9), row("quiet", 7), row("quiet", 19)]
        let now = date(hour, 30)
        let phone = WidgetSnapshot.make(medications: meds, derivedIntakes: rows, now: now, calendar: calendar)
        let wrist = watch(meds, rows, at: now).nextOpenDose(now: now)
        if let named = phone.nextDose {
            #expect(wrist?.scheduledAt == named.scheduledAt)
            #expect(wrist?.medicationName == named.medicationName)
        } else if hour < 20 {
            #expect(wrist != nil, "a dose is still to come today")
        }
    }

    @Test("a window over the whole day: a 07:00 snapshot names what the phone widget names", arguments: 14 ... 95)
    func windowOverTheDay(quarter: Int) {
        let time = { TimeOfDay(hour: $0, minute: 0) }
        let web = Medication(
            id: "a", name: "A", dose: "1",
            schedule: MedicationSchedule(entries: [ScheduleEntry(
                cadence: .daily, timesOfDay: [time(8), time(13), time(20)], windowStart: time(8), windowEnd: time(20)
            )]),
            notificationsEnabled: true, active: true
        )
        let rows = [row("a", 8), row("a", 13), row("a", 20)]
        let now = date(0, quarter * 15)
        let phone = WidgetSnapshot.make(medications: [web], derivedIntakes: rows, now: date(7), calendar: calendar)
        let wrist = watch([web], rows, at: date(7))
        if let named = phone.surfacedDose(at: now) {
            #expect(wrist.nextOpenDose(now: now)?.scheduledAt == named.scheduledAt)
        }
        if quarter == 53 { #expect(wrist.nextOpenDose(now: now)?.id == "a-13") }
        if quarter >= 72 { #expect(wrist.nextOpenDose(now: now)?.id == "a-20") }
    }

    @Test("a 07:00 snapshot names the evening dose at 19:00, the morning never confirmed")
    func oldSnapshotMovesOn() {
        let meds = [med("a", hours: [8, 20], grace: 60)]
        let snap = watch(meds, [row("a", 8), row("a", 20)], at: date(7))
        #expect(snap.nextOpenDose(now: date(8, 30))?.id == "a-8")
        #expect(snap.nextOpenDose(now: date(19))?.id == "a-20")
        #expect(snap.doses.contains { $0.id == "a-8" && $0.isActionable }, "the missed dose stays in the watch app's list")
    }

    @Test("the snapshot carries grace, phase and snooze time per dose")
    func perDoseFields() {
        let until = date(8, 45)
        let snap = watch(
            [med("a", hours: [8], grace: 60), med("b", hours: [9], reminders: false)],
            [row("a", 8, .snoozed, snoozedUntil: until), row("b", 9, .missed)],
            at: date(8, 10)
        )
        #expect(snap.doses[0].openUntil == date(9))
        #expect(snap.doses[0].snoozedUntil == until)
        #expect(snap.doses[0].phase == WatchSnapshot.Dose.snoozedPhase)
        #expect(snap.doses[0].isReminded == true)
        #expect(snap.doses[1].phase == MedicationDosePhase.missed.rawValue)
        #expect(snap.doses[1].isReminded == false)
        #expect(snap.nextDoseID == "a-8")
    }

    @Test("the wrist keeps the phone widget's window")
    func windowMatchesPhoneWidget() {
        #expect(WatchSnapshot.Dose.surfaceLead == MedicationLiveActivityPlan.leadWindow)
        #expect(WatchSnapshot.Dose.defaultGrace == MedicationLiveActivityPlan.overdueGrace)
    }
}

// swiftlint:enable force_unwrapping
