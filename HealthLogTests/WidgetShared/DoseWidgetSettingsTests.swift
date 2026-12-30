import Foundation
@testable import HealthLog
import Testing

/// **#368 — the iPhone's dose widget with its settings.** One medication
/// or all, the next dose or the count, several of one time, and what an empty
/// moment says. A placed widget from before has no setting and shows the next
/// dose of all.
@Suite("Dose widget settings on the iPhone (#368)")
struct DoseWidgetSettingsTests {
    static let words = PhoneDoseContent.Words(
        nextDose: "Next", takenToday: "Taken today", openApp: "Open app", nothingDue: "Nothing due", stillOpen: "Still open",
        anotherOpen: "Another is open", recorded: "Saved", queued: "Queued", medicationGone: "Gone", count: { "\($0) medications" },
        more: { "\($0) more" },
        due: { "due at \(Self.hour($0))" }, overdue: "overdue", overdueSince: { "overdue since \($0)" },
        weekday: { "Day \(Calendar.current.component(.day, from: $0))" },
        taken: { "\($0) of \($1)" }, clock: { Self.hour($0) },
        ringClock: { WidgetRingClock(Self.hour($0)) }, when: { WidgetReadingAge.ahead(
            $0,
            now: $1,
            locale: Locale(identifier: "en"),
            clock: Self.hour
        ) }
    )

    private static func hour(_ date: Date) -> String {
        "\(Calendar.current.component(.hour, from: date)):00"
    }

    private static func at(_ hour: Int, day: Int = 24) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour)) ?? .distantPast
    }

    private static func med(_ id: String, _ hours: [Int], reminds: Bool = true) -> Medication {
        Medication(
            id: id, name: id, dose: "1", schedule: MedicationSchedule(times: hours.map { TimeOfDay(hour: $0, minute: 0) }),
            notificationsEnabled: reminds, active: true
        )
    }

    private static func row(_ id: String, _ hour: Int, _ status: IntakeStatus = .pending) -> MedicationIntake {
        MedicationIntake(id: "\(id)-\(hour)", medicationId: id, scheduledAt: at(hour), status: status)
    }

    private static func snapshot(_ medications: [Medication], _ rows: [MedicationIntake], at hour: Int) -> WidgetSnapshot {
        WidgetSnapshot.make(medications: medications, derivedIntakes: rows, now: at(hour))
    }

    /// What the widget's provider builds for one moment.
    private static func content(
        _ snapshot: WidgetSnapshot, at date: Date, show: PhoneDoseContent.Show = .next, medication: String? = nil
    ) -> PhoneDoseContent {
        let mine = snapshot.showing(medicationID: medication)
        return PhoneDoseContent(
            mine.doseMoment(at: date, now: date, ledger: [], tap: nil), of: mine, at: date, show: show, medicationID: medication,
            medication: medication
        )
    }

    @Test("three at one time are three, also once they are due")
    func together() {
        let meds = ["A", "B", "C"].map { Self.med($0, [8]) } + [Self.med("D", [20])]
        let rows = ["A", "B", "C"].map { Self.row($0, 8) } + [Self.row("D", 20)]
        for hour in [7, 9] {
            let content = Self.content(Self.snapshot(meds, rows, at: hour), at: Self.at(hour))
            let line = content.line(at: Self.at(hour), words: Self.words)
            #expect(line.name == "3 medications" && line.headline == .time("8:00"))
            #expect(["A", "B", "C"].allSatisfy(line.spoken.full.contains))
            // On the Home Screen a button for the first one stands beside it.
            #expect(content.dose.map { content.dueLine($0, at: Self.at(hour), words: Self.words) } == "due at 8:00, 2 more")
        }
        let evening = Self.content(Self.snapshot(meds, rows, at: 19), at: Self.at(19), medication: "D")
        #expect(evening.dose.map { evening.dueLine($0, at: Self.at(19), words: Self.words) } == "due at 20:00")
        // One of them tapped: the others stay, though both were due when the app last wrote.
        let due = Self.snapshot(meds, rows, at: 9)
        let first = due.nextDose
        let next = due.surfacedDose(at: Self.at(9), settled: { $0 == first })
        #expect(next != nil && next?.medicationId != first?.medicationId && next?.scheduledAt == Self.at(8))
    }

    @Test("set to one medication, only its doses and its count show")
    func oneMedication() {
        let snapshot = Self.snapshot(
            [Self.med("A", [8]), Self.med("B", [8, 20])], [Self.row("A", 8), Self.row("B", 8, .taken), Self.row("B", 20)], at: 9
        )
        #expect(Self.content(snapshot, at: Self.at(9)).dose?.medicationId == "A")
        let one = Self.content(snapshot, at: Self.at(9), medication: "B")
        #expect(one.dose == nil && one.ahead?.scheduledAt == Self.at(20))
        #expect(one.counts?.taken == 1 && one.counts?.scheduled == 2)
        #expect(snapshot.showing(medicationID: nil) == snapshot)
        let gone = Self.content(snapshot, at: Self.at(9), medication: "x").line(at: Self.at(9), words: Self.words)
        #expect(gone.headline == .message("Gone") && gone.name == nil, "never another medication in its place")
    }

    @Test("a medication without reminders is named once the widget is set to it")
    func quietMedication() {
        let snapshot = Self.snapshot([Self.med("Q", [8, 20], reminds: false)], [Self.row("Q", 8), Self.row("Q", 20)], at: 9)
        #expect(Self.content(snapshot, at: Self.at(9)).dose == nil)
        let set = Self.content(snapshot, at: Self.at(9), medication: "Q")
        #expect(set.dose?.scheduledAt == Self.at(8))
        #expect(Self.content(snapshot, at: Self.at(19), medication: "Q").dose != nil)
    }

    @Test("nothing due at noon names the evening, without a check mark")
    func emptyMoment() {
        let meds = [Self.med("A", [8, 20])]
        let open = Self.content(Self.snapshot(meds, [Self.row("A", 8, .taken), Self.row("A", 20)], at: 12), at: Self.at(12))
        #expect(!open.isDayDone && !open.symbol.contains("checkmark"))
        #expect(open.line(at: Self.at(12), words: Self.words).headline == .time("20:00"))
        let ring = open.ring(at: Self.at(12), words: Self.words)
        #expect(ring.value == "20:00" && ring.fraction == 0.5)

        let done = Self.content(Self.snapshot(meds, [Self.row("A", 8, .taken), Self.row("A", 20, .taken)], at: 21), at: Self.at(21))
        #expect(done.isDayDone && done.symbol == "checkmark.circle")
        let line = done.line(at: Self.at(21), words: Self.words)
        #expect(line.headline == .message("2 of 2") && line.detail == "Tomorrow 8:00 A", "no check mark beside a time to come")
        #expect(line.headline == .message(done.restText(Self.words)), "the same sentence in every size")
        let closed = done.ring(at: Self.at(21), words: Self.words)
        #expect(closed.fraction == 1 && closed.value.isEmpty)
        // Drawn for the next day the old count says nothing.
        #expect(Self.content(Self.snapshot(meds, [Self.row("A", 20, .taken)], at: 21), at: Self.at(1, day: 25)).counts == nil)
    }

    /// 08:00 was never confirmed, its time is over, and nothing else is due.
    @Test("an earlier dose that is open is never \"nothing due\"", arguments: [IntakeStatus.pending, .snoozed, .missed, .unknown])
    func earlierIsOpen(status: IntakeStatus) {
        let meds = [Self.med("A", [8]), Self.med("B", [9])]
        let snapshot = Self.snapshot(meds, [Self.row("A", 8, status), Self.row("B", 9, .taken)], at: 14)
        let content = Self.content(snapshot, at: Self.at(14))
        #expect(content.dose == nil && content.ahead != nil, "tomorrow is known, and does not hide it")
        let line = content.line(at: Self.at(14), words: Self.words)
        #expect(line.headline == .message("Still open") && line.detail == "1 of 2" && line.symbol == "pills")
        #expect(content.restText(Self.words) == "Still open")
        let ring = content.ring(at: Self.at(14), words: Self.words)
        #expect(ring.value == "1/2" && ring.fraction == 0.5)
        // The widget set to the one that is taken has nothing to add.
        #expect(!Self.content(snapshot, at: Self.at(14), medication: "B").isStillOpen)
        #expect(Self.content(snapshot, at: Self.at(14), medication: "A").isStillOpen)
        // Drawn ahead for the next day it says nothing of that day.
        #expect(!Self.content(snapshot, at: Self.at(1, day: 25)).isStillOpen)
    }

    @Test("one still to come today is named with the count beside it, one skipped is not open")
    func earlierIsOpenBeforeTheNext() {
        let meds = [Self.med("A", [8, 20])]
        let open = Self.content(Self.snapshot(meds, [Self.row("A", 8), Self.row("A", 20)], at: 14), at: Self.at(14))
        let line = open.line(at: Self.at(14), words: Self.words)
        #expect(line.headline == .time("20:00") && line.detail == "0 of 2")
        let skipped = Self.content(
            Self.snapshot([Self.med("A", [8])], [Self.row("A", 8, .skipped)], at: 14), at: Self.at(14)
        )
        #expect(!skipped.isStillOpen && !skipped.isDayDone)
    }

    @Test("a dose without reminders is open from its time on, and the widget draws that moment")
    func quietIsOpen() {
        let snapshot = Self.snapshot([Self.med("Q", [13], reminds: false)], [Self.row("Q", 13)], at: 9)
        #expect(Self.content(snapshot, at: Self.at(12)).line(at: Self.at(12), words: Self.words).headline == .message("Nothing due"))
        #expect(
            Self.content(snapshot, at: Self.at(13)).line(at: Self.at(13), words: Self.words).headline == .message("Open app"),
            "four hours old, it may have been taken since"
        )
        let fresher = Self.snapshot([Self.med("Q", [13], reminds: false)], [Self.row("Q", 13)], at: 12)
        #expect(Self.content(fresher, at: Self.at(13)).line(at: Self.at(13), words: Self.words).headline == .message("Still open"))
        #expect(snapshot.upcomingFrameDates(after: Self.at(9)).contains(Self.at(13)))
        // Taken by a tap the app has not written yet.
        let tap = WidgetDoseOutcomeStore.Outcome(medicationId: "Q", scheduledAt: Self.at(13), kind: .queued, at: Self.at(12))
        #expect(snapshot.doseMoment(at: Self.at(13), now: Self.at(13), ledger: [], tap: tap).glance == .nothing)
    }

    @Test("no mix of doses closes the ring or shows a check mark while one is open", arguments: [IntakeStatus.pending, .taken, .skipped])
    func neverDoneWhileOpen(first: IntakeStatus) {
        let meds = [Self.med("A", [8]), Self.med("B", [13], reminds: false), Self.med("C", [21])]
        for second in [IntakeStatus.pending, .taken, .skipped] {
            for third in [IntakeStatus.pending, .taken, .skipped] {
                let rows = [Self.row("A", 8, first), Self.row("B", 13, second), Self.row("C", 21, third)]
                let snapshot = Self.snapshot(meds, rows, at: 7)
                for hour in 7 ... 23 {
                    for show in [PhoneDoseContent.Show.next, .taken] {
                        let content = Self.content(snapshot, at: Self.at(hour), show: show)
                        let isDone = rows.allSatisfy { $0.status == .taken }
                        let line = content.line(at: Self.at(hour), words: Self.words)
                        let isPastOpen = rows.contains { $0.status == .pending && $0.scheduledAt <= Self.at(hour) }
                        #expect(!(isPastOpen && line.headline == .message("Nothing due")), "\(first) \(second) \(third) at \(hour)")
                        let says = content.line(at: Self.at(hour), words: Self.words).symbol.contains("checkmark")
                            || content.ring(at: Self.at(hour), words: Self.words).fraction >= 1
                        #expect(!says || isDone, "\(first) \(second) \(third) at \(hour)")
                    }
                }
            }
        }
    }

    @Test("a tap on the dose keeps its sentence, and the count waits for the app")
    func settled() {
        let dose = WidgetSnapshot.NextDose(medicationId: "A", medicationName: "A", doseText: "", scheduledAt: Self.at(8))
        let content = PhoneDoseContent(
            presentation: .settled(queued: true), dose: dose, together: ["A"], counts: .init(scheduled: 1, taken: 0)
        )
        let line = content.line(at: Self.at(8), words: Self.words)
        #expect(line.headline == .message("Queued") && line.detail == "A")
        let ring = content.ring(at: Self.at(8), words: Self.words)
        #expect(ring.value.isEmpty && ring.fraction == 0)
    }

    @Test("a snapshot from before the settings still reads, and an old one claims nothing about the list")
    func olderSnapshot() throws {
        let current = Self.snapshot([Self.med("A", [8])], [Self.row("A", 8)], at: 7)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(current)) as? [String: Any])
        #expect(object.removeValue(forKey: "doseDetail") != nil)
        let older = try JSONDecoder().decode(WidgetSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(older.doseDetail == nil && older.nextDose == current.nextDose)
        #expect(older.hasMedication("x"))
        #expect(older.showing(medicationID: "A").nextDose == current.nextDose)
        #expect(older.showing(medicationID: "x").nextDose == nil)
    }

    @Test(
        "the ring tells the morning from the evening on a 12-hour clock",
        arguments: ["en_US", "ko_KR", "es_MX", "de_DE", "ru_RU", "zh_Hans_CN"]
    )
    func ringClock(identifier: String) {
        for cycle in [Locale.HourCycle.oneToTwelve, .zeroToTwentyThree] {
            var parts = Locale.Components(identifier: identifier)
            parts.hourCycle = cycle
            let locale = Locale(components: parts)
            let clocks = [8, 20].map {
                WidgetRingClock(HLTimeFormat.shortTime(Self.at($0), locale: locale, timeZone: .current))
            }
            let rings = clocks
                .map { WidgetRingContent.nextDose(symbol: "pills", time: $0, fraction: 0, spoken: .make(name: "", parts: [])) }
            #expect(clocks[0] != clocks[1] && rings[0] != rings[1])
            #expect(clocks.allSatisfy { ($0.dayPeriod != nil) == (cycle == .oneToTwelve) }, "\(clocks)")
            #expect(clocks.allSatisfy { $0.time.count <= 5 && $0.time.hasSuffix(":00") }, "\(clocks)")
        }
    }

    @Test("the Watch rules that mirror the iPhone's stay in step")
    func watchRules() {
        #expect(WatchSnapshot.Dose.takeLead == DoseTakeRule.dueLead)
        #expect(WatchSnapshot.Dose.cardLead == NextDoseRelevance.leadWindow)
        #expect(WatchSnapshot.Dose.cardTrail == NextDoseRelevance.trailWindow)
        #expect(WatchSnapshot.medicationsModule == ModuleKey.medications.wireKey)
        #expect(WatchSnapshot.moodModule == ModuleKey.mood.wireKey)
    }
}
