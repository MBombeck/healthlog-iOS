import Foundation
@testable import HealthLog
import Testing

/// **#368 — what a dose widget says over a whole day out of one snapshot.**
///
/// The app may not run for hours. A snapshot from 21:00 said "open the app" at
/// 08:05 and "nothing due" from 11:00 on, with the 08:00 dose neither taken
/// nor skipped. These build every hour of the day the way the widget, "My
/// overview" and the control do.
@Suite("What a dose surface says at one moment (#368)")
struct DoseMomentTests {
    private static let words = DoseWidgetSettingsTests.words

    private static func at(_ hour: Int, _ minute: Int = 0, day: Int = 25) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute)) ?? .distantPast
    }

    private static func med(_ id: String, _ hours: [Int], reminds: Bool = true) -> Medication {
        Medication(
            id: id, name: id, dose: "1", schedule: MedicationSchedule(times: hours.map { TimeOfDay(hour: $0, minute: 0) }),
            notificationsEnabled: reminds, active: true
        )
    }

    /// Today's rows for every planned dose of `day`, open unless in `taken`.
    private static func snapshot(
        _ medications: [Medication], at written: Date, day: Int = 25, taken: Set<String> = []
    ) -> WidgetSnapshot {
        let rows = medications.flatMap { medication in
            medication.schedule.entries.flatMap(\.timesOfDay).map { time in
                let id = "\(medication.id)-\(time.hour)"
                return MedicationIntake(
                    id: id, medicationId: medication.id, scheduledAt: at(time.hour, day: day),
                    status: taken.contains(id) ? .taken : .pending
                )
            }
        }
        return WidgetSnapshot.make(medications: medications, derivedIntakes: rows, now: written)
    }

    private struct Picture {
        let moment: DoseMoment
        let content: PhoneDoseContent
        let line: WidgetDoseContent
    }

    private static func picture(
        _ snapshot: WidgetSnapshot, at date: Date, show: PhoneDoseContent.Show = .next, medication: String? = nil,
        tap: WidgetDoseOutcomeStore.Outcome? = nil
    ) -> Picture {
        let mine = snapshot.showing(medicationID: medication)
        let moment = mine.doseMoment(at: date, now: date, ledger: [], tap: tap)
        let content = PhoneDoseContent(moment, of: mine, at: date, show: show, medicationID: medication, medication: medication)
        return Picture(moment: moment, content: content, line: content.line(at: date, words: words))
    }

    /// The hours of the day in steps of five minutes.
    private static let day = stride(from: 0, to: 24 * 60, by: 5).map { at(0).addingTimeInterval(Double($0) * 60) }

    /// The invariant, for every way the widget can be set. `open` are the
    /// doses that were open when the snapshot was written.
    private static func expectHonest(
        _ snapshot: WidgetSnapshot, medication: String?, open: [Date], from: Date, _ comment: String
    ) {
        for date in day where date >= from {
            let picture = picture(snapshot, at: date, medication: medication)
            let come = open.filter {
                $0 <= date && (Calendar.current.isDate($0, inSameDayAs: date) || date.timeIntervalSince($0) <= 4 * 3600)
            }
            let isUnknown = come.contains { $0.timeIntervalSince(snapshot.generatedAt) > WidgetTimelinePolicy.dueSnapshotMaxLead }
            let note = Comment(rawValue: "\(comment), \(medication ?? "all") at \(date.formatted(.dateTime.hour().minute()))")
            if isUnknown || date.timeIntervalSince(snapshot.generatedAt) > WidgetTimelinePolicy.nextDoseStaleThreshold {
                #expect(picture.moment.glance == .unknown && picture.line.headline == .message("Open app"), note)
                #expect(picture.content.dose == nil, "no button")
                let ring = picture.content.ring(at: date, words: words)
                #expect(ring.value.isEmpty && ring.symbol == PhoneDoseContent.stale, note)
                let count = Self.picture(snapshot, at: date, show: .taken, medication: medication)
                #expect(count.line.headline == .message("Open app"), note)
            } else if come.isEmpty {
                #expect(picture.moment.glance != .stillOpen && !picture.moment.isAnotherOpen, note)
            } else {
                #expect(picture.line.headline != .message("Nothing due"), note)
                let isEachNamed = come.allSatisfy { time in picture.moment.together.contains { $0.scheduledAt == time } }
                let isSaid = picture.line.headline == .message("Still open")
                    || picture.line.detail == "Another is open" || picture.line.detail?.contains(" of ") == true
                #expect(isEachNamed || isSaid, note)
            }
        }
    }

    @Test("a snapshot of the evening before never calls the next day done", arguments: [[8], [8, 20], [8, 13, 20]], [true, false])
    func eveningSnapshot(hours: [Int], reminds: Bool) {
        let snapshot = Self.snapshot([Self.med("A", hours, reminds: reminds), Self.med("B", [22])], at: Self.at(21, day: 24), day: 24)
        let ofTheDay = hours.map { Self.at($0) }
        Self.expectHonest(snapshot, medication: nil, open: ofTheDay + [Self.at(22, day: 24)], from: Self.at(0), "21:00")
        Self.expectHonest(snapshot, medication: "A", open: ofTheDay, from: Self.at(0), "21:00")
        // The case as reported: past the three hours in which a dose is named.
        for time in [Self.at(8, 5), Self.at(11, 5), Self.at(12, 30)] {
            #expect(Self.picture(snapshot, at: time).line.headline == .message("Open app"))
        }
    }

    @Test("a snapshot of the morning, with and without reminders", arguments: [true, false])
    func morningSnapshot(reminds: Bool) {
        let meds = [Self.med("A", [8, 20], reminds: reminds), Self.med("B", [12])]
        for written in [Self.at(7), Self.at(10, 30), Self.at(12, 10)] {
            let snapshot = Self.snapshot(meds, at: written)
            Self.expectHonest(snapshot, medication: nil, open: [Self.at(8), Self.at(12), Self.at(20)], from: written, "\(written)")
            Self.expectHonest(snapshot, medication: "A", open: [Self.at(8), Self.at(20)], from: written, "\(written)")
            Self.expectHonest(snapshot, medication: "B", open: [Self.at(12)], from: written, "\(written)")
        }
        // Written at 07:00 it can vouch for 08:00 and not for 12:00.
        let seven = Self.snapshot([Self.med("B", [12])], at: Self.at(7))
        #expect(Self.picture(seven, at: Self.at(12, 5)).moment.glance == .unknown)
        #expect(Self.picture(seven, at: Self.at(15, 5)).moment.glance == .unknown, "an old state is never \"still open\"")
    }

    @Test("a later dose that is named says that an earlier one is open")
    func laterDoseIsNamed() {
        let snapshot = Self.snapshot([Self.med("A", [8]), Self.med("B", [14])], at: Self.at(13))
        let due = Self.picture(snapshot, at: Self.at(14))
        #expect(due.moment.dose?.medicationId == "B" && due.moment.isAnotherOpen)
        #expect(due.line.headline == .time("14:00") && due.line.detail == "0 of 2")
        #expect(due.content
            .dueLine(due.moment.dose ?? snapshot.knownDoses[0], at: Self.at(14), words: Self.words) == "due at 14:00, 0 of 2")
        // Tapped: the check mark is for that one, and the other stays said.
        let tap = WidgetDoseOutcomeStore.Outcome(medicationId: "B", scheduledAt: Self.at(14), kind: .recorded, at: Self.at(14, 1))
        let saved = Self.picture(snapshot, at: Self.at(14, 2), tap: tap)
        #expect(saved.line.headline == .message("Saved") && saved.line.detail == "Another is open")
        #expect(!saved.content.isDayDone)
        // Before 14:00 is near, the ring holds the count and not that time alone.
        let ahead = Self.picture(Self.snapshot([Self.med("A", [8]), Self.med("B", [20])], at: Self.at(14)), at: Self.at(14))
        #expect(ahead.content.ring(at: Self.at(14), words: Self.words).value == "0/2")
        #expect(ahead.line.headline == .time("20:00") && ahead.line.detail == "0 of 2")
    }

    @Test("an overdue dose says so in every size, and the widget keeps its button")
    func overdueIsNamed() {
        let snapshot = Self.snapshot([Self.med("A", [8]), Self.med("B", [8])], at: Self.at(7), taken: ["B-8"])
        let late = Self.picture(snapshot, at: Self.at(10))
        #expect(late.moment.dose?.medicationId == "A" && late.moment.presentation == .open(notSaved: false))
        #expect(late.line.headline == .time("8:00") && late.line.detail == "overdue")
        #expect(late.moment.dose.map { late.content.dueLine($0, at: Self.at(10), words: Self.words) } == "overdue since 8:00")
        let later = Self.picture(snapshot, at: Self.at(12, 5))
        #expect(later.moment.glance == .stillOpen && later.line.headline == .message("Still open"))
    }

    /// The switch that hides medication names covers the lists this widget
    /// added to the snapshot, and the name the widget was set to.
    @Test("no list of the snapshot shows a hidden name")
    func hiddenNames() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = WidgetSnapshotStore(url: url)
        try store.write(Self.snapshot([Self.med("Sertralin", [8, 20]), Self.med("Zink", [8], reminds: false)], at: Self.at(9)))
        let shown = try #require(store.readForDisplay(hidesMedicationNames: true))
        #expect(shown.knownDoses.count > 2)
        #expect(shown.knownDoses.allSatisfy { !["Sertralin", "Zink"].contains($0.medicationName) && $0.doseText.isEmpty })
        #expect(shown.doseDetail?.medications.allSatisfy { !["Sertralin", "Zink"].contains($0.name) } == true)
        #expect(shown.shownName(ofMedication: "Zink", chosen: "Zink", hidesName: true) != "Zink")
        #expect(shown.shownName(ofMedication: "gone", chosen: "Zink", hidesName: true) == nil)
        #expect(shown.knownDoses.contains { $0.takeableUntil != nil }, "the times stay")
    }

    @Test("a dose that is settled asks for nothing, also out of an old snapshot")
    func settledDose() {
        let snapshot = Self.snapshot([Self.med("A", [8])], at: Self.at(21, day: 24), day: 24, taken: ["A-8"])
        let slot = Self.at(8)
        let tap = WidgetDoseOutcomeStore.Outcome(medicationId: "A", scheduledAt: slot, kind: .recorded, at: Self.at(7, 30))
        #expect(Self.picture(snapshot, at: Self.at(8, 5), tap: tap).line.headline == .message("Saved"))
        #expect(Self.picture(snapshot, at: Self.at(12), tap: tap).moment.glance == .nothing)
        let elsewhere = ResolvedDose(
            medicationId: "A", slotAt: slot.addingTimeInterval(20), recordedAt: Self.at(8, 1)
        )
        #expect(snapshot.doseMoment(at: Self.at(12), now: Self.at(12), ledger: [elsewhere], tap: nil).glance == .nothing)
        let failed = WidgetDoseOutcomeStore.Outcome(medicationId: "A", scheduledAt: slot, kind: .notSaved, at: Self.at(7, 58))
        #expect(Self.picture(snapshot, at: Self.at(8, 5), tap: failed).moment.glance == .unknown, "nothing was saved")
    }

    @Test("a late dose does not end at midnight")
    func pastMidnight() {
        let fresh = Self.snapshot([Self.med("A", [23])], at: Self.at(22, day: 24), day: 24)
        #expect(Self.picture(fresh, at: Self.at(23, 30, day: 24)).moment.dose?.medicationId == "A")
        let open = Self.picture(fresh, at: Self.at(0, 30))
        #expect(open.moment.dose?.medicationId == "A", "overdue, and a take still counts")
        #expect(open.line.headline == .time("Day 24 23:00") && open.line.detail == "overdue", "never as one of tonight")
        let old = Self.snapshot([Self.med("A", [23])], at: Self.at(18, day: 24), day: 24)
        #expect(Self.picture(old, at: Self.at(0, 30)).moment.glance == .unknown)
        #expect(Self.picture(old, at: Self.at(3, 5)).moment.glance == .nothing, "then the night is over")
    }

    @Test("someone with many morning doses has all of them in the evening snapshot")
    func manyDoses() {
        let meds = (0 ..< 12).map { Self.med("M\($0)", [6 + $0 % 3]) }
        let snapshot = Self.snapshot(meds, at: Self.at(21, day: 24), day: 24)
        #expect(snapshot.upcomingDoses.count == 12)
        for medication in meds {
            #expect(Self.picture(snapshot, at: Self.at(9), medication: medication.id).moment.glance == .unknown)
        }
    }

    /// WidgetKit shows a frame until the next one. A moment at which the rule
    /// says something else and that has no frame is a widget that lies.
    @Test("every change has a frame of its own", arguments: [true, false])
    func framesCoverTheDay(reminds: Bool) {
        let meds = [Self.med("A", [8, 20], reminds: reminds), Self.med("B", [13]), Self.med("C", [8])]
        for written in [Self.at(21, day: 24), Self.at(7), Self.at(12, 30)] {
            for medication in [nil, "A", "B"] {
                let snapshot = Self.snapshot(
                    meds, at: written, day: Calendar.current.component(.day, from: written), taken: ["C-8"]
                ).showing(medicationID: medication)
                let midnight = WidgetTimelinePolicy.complianceReload(after: written)
                let frames = ([written, midnight] + snapshot.upcomingFrameDates(after: written)).sorted()
                for minute in stride(from: 1, to: 26 * 60, by: 1) {
                    let date = written.addingTimeInterval(Double(minute) * 60)
                    guard let shown = frames.last(where: { $0 <= date }) else { continue }
                    #expect(
                        Self.moment(snapshot, shown) == Self.moment(snapshot, date),
                        "\(medication ?? "all"), written \(written), at \(date)"
                    )
                }
            }
        }
    }

    private static func moment(_ snapshot: WidgetSnapshot, _ date: Date) -> DoseMoment {
        snapshot.doseMoment(at: date, now: date, ledger: [], tap: nil)
    }

    @Test("the control never says that nothing is due while a dose is open")
    func control() {
        let evening = Self.snapshot([Self.med("A", [8, 20])], at: Self.at(21, day: 24), day: 24)
        for date in Self.day where date >= Self.at(8) {
            #expect(MarkNextDoseTakenIntent.decide(snapshot: evening, outcome: nil, ledger: [], now: date) == .stale)
        }
        let morning = Self.snapshot([Self.med("A", [8])], at: Self.at(7))
        #expect(MarkNextDoseTakenIntent.decide(snapshot: morning, outcome: nil, ledger: [], now: Self.at(12, 5)) == .stillOpen)
    }

    /// Whoever picks a dose out of the snapshot by itself skips the rule.
    @Test("no widget and no intent decides on its own")
    func oneRule() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var asks = 0
        for folder in ["HealthLog/Intents", "HealthLogWidgets"] {
            let names = try FileManager.default.contentsOfDirectory(atPath: root.appending(path: folder).path)
            for name in names where name.hasSuffix(".swift") {
                let source = try String(contentsOf: root.appending(path: "\(folder)/\(name)"), encoding: .utf8)
                asks += source.contains(".doseMoment(") ? 1 : 0
                for shortcut in [
                    ".surfacedDose(", ".doseToName(", ".upcomingDoses", ".doseAhead(", ".unresolved", "isNextDoseUntrusted(",
                    "isNextDoseStale("
                ] {
                    #expect(!source.contains(shortcut), "\(folder)/\(name) reads \(shortcut)")
                }
            }
        }
        #expect(asks == 2)
    }
}
