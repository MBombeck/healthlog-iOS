import Foundation
import Testing

/// **#366 — the watch face over a day**: a tap shows at once (F8), the
/// morning is known after midnight (F9), and every change has its own entry.
@Suite("Watch dose widget over time (#366)")
struct WatchDoseFramesTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    /// Hours from 2026-12-23 00:00 UTC; 32 is 08:00 the next day.
    private static func at(_ hour: Double) -> Date {
        Date(timeIntervalSince1970: 1_797_984_000 + hour * 3600)
    }

    private static func dose(
        _ id: String, _ hour: Double, taken: Bool = false, snoozedUntil: Date? = nil, medicationID: String? = nil, text: String = ""
    ) -> WatchSnapshot.Dose {
        WatchSnapshot.Dose(
            id: id, medicationName: id, doseText: text, scheduledAt: at(hour), isTaken: taken, isActionable: !taken,
            isInjection: false, snoozedUntil: snoozedUntil, medicationID: medicationID ?? id
        )
    }

    private static func snapshot(
        _ doses: [WatchSnapshot.Dose],
        upcoming: [WatchSnapshot.Dose]? = nil,
        at generatedAt: Double,
        score: WatchSnapshot.HealthScoreGlance? = nil,
        latest: WatchSnapshot.LatestMeasurement? = nil,
        owner: String? = "a"
    ) -> WatchSnapshot {
        WatchSnapshot(
            doses: doses, scheduledCount: doses.count, takenCount: doses.count(where: \.isTaken), recentMoodScore: nil,
            signedIn: true, healthScore: score, latestMeasurement: latest, generatedAt: at(generatedAt),
            dosesAsOf: at(generatedAt), ownerHash: owner,
            extras: upcoming.map { WatchSnapshotExtras(upcomingDoses: $0) }
        )
    }

    private static func tapped(
        _ dose: WatchSnapshot.Dose, _ status: WatchIntakeStatus, at hour: Double, answer: WatchAckOutcome? = nil
    ) -> WatchDoseTracker {
        var tracker = WatchDoseTracker()
        tracker.record(
            doseID: dose.id, actionID: "a1", status: status, at: at(hour), snoozeMinutes: 30,
            medicationID: dose.medicationID, slot: dose.scheduledAt
        )
        if let answer { tracker.resolve(WatchAck(id: "a1", outcome: answer, at: at(hour + 0.01))) }
        return tracker
    }

    private static func glance(
        _ snapshot: WatchSnapshot, _ hour: Double, _ tracker: WatchDoseTracker = WatchDoseTracker()
    ) -> WatchSnapshot.DoseGlance {
        snapshot.doseGlance(now: at(hour), calendar: calendar, tracker: tracker)
    }

    // MARK: - Over midnight

    @Test("noon still open, the next one at midnight: the face names it an hour before and can take it")
    func dueAtMidnight() {
        let midnight = Self.dose("m24", 24, medicationID: "m")
        let snap = Self.snapshot([Self.dose("m12", 12, medicationID: "m")], upcoming: [midnight, Self.dose("m36", 36)], at: 22)
        let frame = snap.doseFrame(at: Self.at(23.8), calendar: Self.calendar, tracker: WatchDoseTracker())
        #expect(frame.dose?.id == "m24")
        #expect(frame.isTakeable)
        #expect(Self.glance(snap, 22.8) != .dose(midnight))
        let done = Self.snapshot([Self.dose("m12", 12, taken: true, medicationID: "m")], upcoming: [midnight], at: 22)
        #expect(Self.glance(done, 23.8) == .allDone)
    }

    // MARK: - F8: a tap shows at once

    @Test("a tapped dose gives way to the next one, and says it is being sent")
    func tapMovesOn() {
        let first = Self.dose("d8", 8)
        let snap = Self.snapshot([first, Self.dose("d9", 9)], at: 7)
        let tracker = Self.tapped(first, .taken, at: 8)
        #expect(Self.glance(snap, 8) == .dose(first))
        let frame = snap.doseFrame(at: Self.at(8), calendar: Self.calendar, tracker: tracker)
        #expect(frame.dose?.id == "d9")
        #expect(frame.isSending)
        #expect(frame.counts?.taken == 0, "only the phone counts a dose as taken")
    }

    @Test("the last dose reads as being sent, never as all done, until the phone answers", arguments: [
        WatchIntakeStatus.taken, .skipped
    ])
    func lastDoseWaits(status: WatchIntakeStatus) {
        let dose = Self.dose("d8", 8)
        let snap = Self.snapshot([dose], at: 7)
        #expect(Self.glance(snap, 8.1, Self.tapped(dose, status, at: 8)) == .sending)
        #expect(Self.glance(snap, 8.1, Self.tapped(dose, status, at: 8, answer: .saved)) == .allDone)
        #expect(Self.glance(snap, 8.1, Self.tapped(dose, status, at: 8, answer: .queued)) == .allDone)
    }

    @Test("a failed tap brings the dose back, a snooze keeps it with its new time")
    func failedAndSnoozed() {
        let dose = Self.dose("d8", 8)
        let snap = Self.snapshot([dose], at: 7)
        #expect(Self.glance(snap, 8.1, Self.tapped(dose, .taken, at: 8, answer: .failed)) == .dose(dose))
        guard case let .dose(later) = Self.glance(snap, 8.1, Self.tapped(dose, .snoozed, at: 8)) else {
            Issue.record("a snoozed dose stays next")
            return
        }
        #expect(later.snoozedUntil == Self.at(8.5))
    }

    @Test("what was tapped survives a restart of the watch app")
    func trackerIsStored() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("watch-doses-\(UUID().uuidString).json")
        let store = WatchLocalStore<WatchDoseTracker>(url: url)
        #expect(store.read() == nil)
        let tracker = Self.tapped(Self.dose("d8", 8), .taken, at: 8.123_456)
        store.write(tracker)
        #expect(store.read() == tracker)
        store.clear()
        #expect(store.read() == nil)
    }

    @Test("not saved is still there after a restart; what is settled is not")
    func entriesSurvive() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("watch-entries-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = WatchLocalStore<WatchEntryState>(url: url)
        var state = WatchEntryState()
        let failed = WatchAction.logMeasurement(kind: .weight, value: 72, at: Self.at(8))
        let saved = WatchAction.logMeasurement(kind: .pulse, value: 60, at: Self.at(9))
        state.measurements.record(failed)
        state.measurements.resolve(WatchAck(id: failed.id, outcome: .failed))
        state.measurements.record(saved)
        state.measurements.resolve(WatchAck(id: saved.id, outcome: .saved))
        state.unsent = [.logMood(score: 3, at: Self.at(9))]
        store.write(state)

        var read = try #require(store.read())
        #expect(read == state)
        read.prune(at: Self.at(10))
        #expect(read.measurements.entries.map(\.id) == [failed.id])
        #expect(read.unsent.count == 1, "a tap not handed over yet is never dropped")
        read.prune(at: Self.at(24 * 8))
        #expect(read.measurements.entries.isEmpty)
    }

    // MARK: - F9: after midnight

    @Test("after midnight the morning dose is next, without the phone")
    func morningIsKnown() {
        let morning = Self.dose("synth:m1", 32)
        let snap = Self.snapshot([Self.dose("d20", 20, taken: true)], upcoming: [morning], at: 21.5)
        #expect(Self.glance(snap, 23) == .allDone)
        #expect(Self.glance(snap, 24) == .dose(morning))
        #expect(Self.glance(snap, 31) == .dose(morning))
        // Due, and the state is from last night: it may have been taken.
        #expect(Self.glance(snap, 32) == .unknown)
        #expect(snap.doseFrame(at: Self.at(25), calendar: Self.calendar, tracker: WatchDoseTracker()).counts == nil)
        #expect(snap.doses(on: Self.at(25), calendar: Self.calendar) == [morning], "the watch app lists it")
    }

    @Test("P4: a late dose stays next past midnight until its time is over, and what was sent ahead is never all done")
    func lateDosePastMidnight() {
        let late = Self.dose("late", 23.5)
        let morning = Self.dose("m", 32)
        let snap = Self.snapshot([late], upcoming: [morning], at: 23)
        #expect(Self.glance(snap, 24.5) == .dose(late))
        #expect(snap.doses(on: Self.at(24.5), calendar: Self.calendar) == [late, morning])
        #expect(Self.glance(snap, 26.5) == .dose(late))
        #expect(Self.glance(snap, 26.6) == .dose(morning), "its grace is over")
        #expect(snap.doseMoments(after: Self.at(24.5), calendar: Self.calendar).contains(Self.at(26.5).addingTimeInterval(1)))
        // Everything known is confirmed, but the new day's list is not here.
        let done = Self.tapped(morning, .taken, at: 30, answer: .saved)
        #expect(Self.glance(snap, 30.5, done) == .unknown)
        // From an evening state too old for the dose the wrist does not know.
        #expect(Self.glance(Self.snapshot([late], upcoming: [morning], at: 20), 24.5) == .unknown)
    }

    @Test("P6: a tap nobody answered asks for the iPhone after a while, also in the timeline drawn before")
    func unansweredOnTheFace() {
        let dose = Self.dose("d8", 8)
        let snap = Self.snapshot([dose, Self.dose("d20", 20)], at: 7)
        let tracker = Self.tapped(dose, .taken, at: 8)
        let frames = snap.doseFrames(from: Self.at(8), calendar: Self.calendar, tracker: tracker)
        #expect(frames.first?.isSending == true)
        let later = frames.last { $0.date <= Self.at(8.25) }
        #expect(later?.isUnsure == true)
        #expect(later?.isSending == false)
        #expect(later?.dose?.id == "d20")
        #expect(Self.glance(Self.snapshot([dose], at: 7), 8.3, tracker) == .unknown, "never all done")
    }

    @Test("yesterday's dose never stands in for today, and an old snapshot names nothing")
    func dayAndAgeLimits() {
        let missed = Self.dose("d20", 20)
        #expect(Self.glance(Self.snapshot([missed], at: 21), 25) == .unknown)
        #expect(Self.glance(Self.snapshot([missed], upcoming: [], at: 21), 25) == .unknown)
        let old = Self.snapshot([], upcoming: [Self.dose("m", 32)], at: 7)
        #expect(Self.glance(old, 24) == .unknown)
        #expect(old.doses(on: Self.at(24), calendar: Self.calendar) == nil)
    }

    @Test("yesterday's dose is judged by its own age, not by today's list", arguments: [
        (18.0, false), (22, false), (23.75, true)
    ])
    func lateDoseHasItsOwnAge(readAt: Double, isTrusted: Bool) throws {
        var late = Self.dose("late", 23.5)
        late.asOf = Self.at(readAt)
        let sent = Self.snapshot([late, Self.dose("d32", 32)], at: 24.2)
        let snap = try #require(WatchTransport.decodeSnapshot(WatchTransport.encode(snapshot: sent)))
        let named = try #require(snap.doses.first)
        #expect(Self.glance(snap, 24.2) == (isTrusted ? .dose(named) : .unknown))
        #expect(snap.doses(on: Self.at(24.2), calendar: Self.calendar)?.first?.isActionable == true, "it can be ticked off either way")
        #expect(snap.isDoseStateUntrusted(for: named, now: Self.at(24.2)) != isTrusted)

        // Known from the plan alone: the age survives the wire as "never".
        late.asOf = .distantPast
        let plan = WatchTransport.decodeSnapshot(WatchTransport.encode(snapshot: Self.snapshot([late], at: 24.2)))
        #expect(plan?.doses.first?.asOf == .distantPast)
    }

    @Test("a dose taken after midnight is not offered again when its row gets another id")
    func choiceFollowsTheSlot() {
        let ahead = Self.dose("synth:m1|2026-12-24T08:00:00Z", 32, medicationID: "m1")
        var tracker = Self.tapped(ahead, .taken, at: 31.5)
        let row = Self.dose("row-7", 32, medicationID: "m1")
        // The phone woke up and sent its list before it got to the tap.
        let fresh = Self.snapshot([row, Self.dose("row-8", 44, medicationID: "m1")], at: 31.6)
        tracker.reconcile(with: fresh)
        #expect(tracker.display(of: row, now: Self.at(31.7)) == .sending)
        #expect(tracker.state(of: "row-7") == .pending)
        #expect(Self.glance(fresh, 31.7, tracker) == .dose(Self.dose("row-8", 44, medicationID: "m1")))
        tracker.reconcile(with: Self.snapshot([Self.dose("row-7", 32, taken: true, medicationID: "m1")], at: 31.8))
        #expect(tracker.marks.isEmpty)
    }

    // MARK: - Every change has its entry

    @Test("minute by minute over a day and a half, the timeline shows what is true", arguments: [6.5, 11.0, 21.5])
    func framesCoverEveryChange(from hour: Double) {
        let doses = [
            Self.dose("a", 8), Self.dose("b", 8.5, snoozedUntil: Self.at(12)), Self.dose("c", 12, taken: true), Self.dose("d", 20)
        ]
        let snap = Self.snapshot(doses, upcoming: [Self.dose("a2", 32), Self.dose("d2", 44)], at: 6)
        let now = Self.at(hour)
        let tracker = Self.tapped(doses[0], .snoozed, at: 6.4)
        let frames = snap.doseFrames(from: now, calendar: Self.calendar, tracker: tracker, offsets: [-1800, 3600])
        #expect(frames.map(\.date) == frames.map(\.date).sorted())
        for minute in 0 ..< 36 * 60 {
            let date = now.addingTimeInterval(Double(minute) * 60)
            let truth = snap.doseFrame(at: date, calendar: Self.calendar, tracker: tracker)
            let shown = frames.last { $0.date <= date }
            #expect(shown?.looksLike(truth) == true, "minute \(minute)")
        }
    }

    // MARK: - Reload only what changed

    private static let reading = WatchSnapshot.LatestMeasurement(
        kindRaw: "weight", title: "Weight", formattedValue: "72.4", unit: "kg", symbol: "scalemass", recordedAt: at(6)
    )

    private static func dosesChanged(
        _ old: WatchSnapshot, _ new: WatchSnapshot, tracker: WatchDoseTracker = WatchDoseTracker(), drawn: Double, now: Double
    ) -> Bool {
        WatchWidgetReload.dosesChanged(
            from: (old, WatchDoseTracker()), to: (new, tracker), drawnStamp: at(drawn), now: at(now), calendar: calendar
        )
    }

    @Test("a push that changes nothing spends no reload; its age moves on once an hour")
    func unchangedPushIsQuiet() {
        let doses = [Self.dose("d8", 8), Self.dose("d20", 20)]
        let old = Self.snapshot(doses, at: 6.5)
        #expect(!Self.dosesChanged(old, Self.snapshot(doses, at: 6.75), drawn: 6.5, now: 6.75))
        #expect(Self.dosesChanged(old, Self.snapshot(doses, at: 7.5), drawn: 6.5, now: 7.5))
        let taken = Self.snapshot([Self.dose("d8", 8, taken: true), doses[1]], at: 6.75)
        #expect(Self.dosesChanged(old, taken, drawn: 6.5, now: 6.75))
        #expect(Self.dosesChanged(old, old, tracker: Self.tapped(doses[0], .taken, at: 6.6), drawn: 6.5, now: 6.6))
        #expect(WatchWidgetReload.kinds(from: old, to: taken, calendar: Self.calendar).isEmpty)
    }

    @Test("a changed amount reaches the face at once, an unchanged one spends no reload")
    func changedAmountReloads() {
        let old = Self.snapshot([Self.dose("d20", 20, text: "5 mg")], at: 14)
        let same = Self.snapshot([Self.dose("d20", 20, text: "5 mg")], at: 14.25)
        let new = Self.snapshot([Self.dose("d20", 20, text: "10 mg")], at: 14.25)
        #expect(Self.dosesChanged(old, new, drawn: 14, now: 14.25))
        #expect(!Self.dosesChanged(old, same, drawn: 14, now: 14.25))
    }

    @Test("hiding the medication name reaches the face at once")
    func hiddenNameReloads() {
        let old = Self.snapshot([Self.dose("d20", 20)], at: 14)
        var new = Self.snapshot([Self.dose("d20", 20)], at: 14.25)
        new.extras = WatchSnapshotExtras(hidesMedicationNames: true)
        #expect(Self.dosesChanged(old, new, drawn: 14, now: 14.25))
    }

    @Test("an empty day is nothing due only once the phone has read its list")
    func emptyDay() {
        #expect(Self.glance(Self.snapshot([], at: 7), 8) == .nothingPlanned)
        #expect(Self.glance(Self.snapshot([], at: 7), 25) == .unknown, "yesterday's empty list says nothing about today")
        var unread = Self.snapshot([], at: 7)
        unread.dosesAsOf = nil
        #expect(Self.glance(unread, 8) == .unknown)
    }

    @Test("score and reading reload their own widget and the overview, a sign-out all of them")
    func kindsPerChange() {
        let base = Self.snapshot([], at: 7, score: .init(score: 80, band: "green", asOf: Self.at(7)), latest: Self.reading)
        func kinds(_ new: WatchSnapshot) -> Set<String> {
            WatchWidgetReload.kinds(from: base, to: new, calendar: Self.calendar)
        }
        let later = Self.snapshot([], at: 9, score: .init(score: 80, band: "green", asOf: Self.at(9)), latest: Self.reading)
        #expect(kinds(later).isEmpty)
        let nextDay = Self.snapshot([], at: 30, score: .init(score: 80, band: "green", asOf: Self.at(30)), latest: Self.reading)
        #expect(kinds(nextDay) == [WatchWidgetKind.healthScore, WatchWidgetKind.overview])
        #expect(kinds(Self.snapshot([], at: 8, score: base.healthScore)) == [WatchWidgetKind.latestMeasurement, WatchWidgetKind.overview])
        #expect(kinds(.placeholder) == WatchWidgetKind.all)
        #expect(WatchWidgetReload.kinds(from: nil, to: base, calendar: Self.calendar) == WatchWidgetKind.all)
        // #370: what only the overview or the rings show.
        var mood = base
        mood.recentMoodScore = 4
        #expect(kinds(mood) == [WatchWidgetKind.overview])
        var rings = base
        rings.extras = WatchSnapshotExtras(rings: [WatchRing(
            id: "SLEEP_SCORE", name: "Sleep score", shortName: "Sleep", valueText: "74", fraction: 0.74, band: "yellow",
            day: "2026-12-23", isStale: false
        )])
        #expect(kinds(rings) == [WatchWidgetKind.healthScore, WatchWidgetKind.overview])
    }

    // MARK: - Which snapshot stands

    @Test("a late fast lane snapshot changes nothing, and never crosses accounts or a sign-out")
    func lateFaceUpdate() {
        let current = Self.snapshot([], at: 9)
        #expect(Self.snapshot([], at: 10).replaces(current, via: .faceUpdate))
        #expect(!Self.snapshot([], at: 8).replaces(current, via: .faceUpdate))
        #expect(!Self.snapshot([], at: 10, owner: "b").replaces(current, via: .faceUpdate))
        #expect(!Self.snapshot([], at: 10).replaces(.placeholder, via: .faceUpdate))
        #expect(!Self.snapshot([], at: 8).replaces(current, via: .storedContext))
        #expect(Self.snapshot([], at: 8).replaces(current, via: .context))
        #expect(WatchSnapshot.placeholder.replaces(current, via: .storedContext), "a sign-out always arrives")
    }

    // MARK: - F13: when a value is from

    @Test("the date line is written for the entry's day, not for the moment it is drawn")
    func valueDates() {
        let evening = Self.at(19.0 + 40.0 / 60)
        let german = Locale(identifier: "de_DE")
        func text(_ hour: Double) -> String {
            WatchValueDate.text(evening, at: Self.at(hour), calendar: Self.calendar, locale: german)
        }
        #expect(text(20) == "19:40")
        #expect(text(24) == "Gestern 19:40")
        #expect(text(47.9) == "Gestern 19:40")
        #expect(text(48) == "23. Dez.")
        #expect(text(10) == "10:00", "a clock that runs behind never shows the future")

        func day(_ hour: Double) -> String? {
            WatchValueDate.shortDay(evening, at: Self.at(hour), calendar: Self.calendar, locale: german)
        }
        #expect(day(23.9) == nil)
        #expect(day(24) == "Mi")
        #expect(day(24 * 8) == "23.12.")
        #expect(WatchValueDate.nextChange(after: evening, calendar: Self.calendar) == Self.at(24))
    }
}

// MARK: - The wire

extension WatchDoseFramesTests {
    @Test("the new fields travel; an older phone sends none, a field that cannot be read costs only itself")
    func extrasOnTheWire() throws {
        var snap = Self.snapshot([Self.dose("d8", 8)], upcoming: [Self.dose("m", 32)], at: 7, latest: Self.reading)
        snap.extras?.readings = [WatchReading(latest: Self.reading, trend: [.init(at: Self.at(6), value: 72.4)])]
        snap.extras?.disabledModules = ["mood"]
        snap.extras?.timeFormat = "H24"
        snap.extras?.medications = [WatchMedicationName(id: "m1", name: "Lisinopril")]
        let back = try #require(WatchTransport.decodeSnapshot(WatchTransport.encode(snapshot: snap)))
        #expect(back == snap)
        #expect(!back.isModuleOn("mood"))
        #expect(back.isModuleOn("medications"))

        func decode(_ json: String) throws -> WatchSnapshot {
            try #require(WatchTransport.decodeSnapshot([WatchTransport.snapshotKey: Data(json.utf8)]))
        }
        let older = try decode(#"{"signedIn":true,"healthScore":{"score":80,"band":"green"}}"#)
        #expect(older.extras == nil)
        #expect(older.healthScore?.asOf == nil)
        #expect(older.isModuleOn("mood"))
        let odd = try decode(#"{"signedIn":true,"extras":{"readings":7,"rings":[{"id":1}],"disabledModules":["mood"]}}"#)
        #expect(odd.extras?.readings == nil)
        #expect(odd.extras?.disabledModules == ["mood"])
        #expect(try decode(#"{"signedIn":true,"extras":"new"}"#).extras == nil)
    }

    @Test("an older watch reads a snapshot with the new fields as before")
    func olderWatchReadsOn() throws {
        // The fields the watch app of 1.7 knew, decoded the way it did.
        struct Old: Decodable {
            struct Dose: Decodable {
                let id: String
                let isActionable: Bool
            }

            let doses: [Dose]
            let signedIn: Bool
            let takenCount: Int
        }
        let snap = Self.snapshot([Self.dose("d8", 8)], upcoming: [Self.dose("m", 32)], at: 7)
        let data = try #require(WatchTransport.encode(snapshot: snap)[WatchTransport.snapshotKey])
        let old = try JSONDecoder().decode(Old.self, from: data)
        #expect(old.doses.map(\.id) == ["d8"], "tomorrow's dose is not among today's")
        #expect(old.signedIn)
    }

    @Test("an intake action names its dose; an older watch names none, an older phone reads past it")
    func doseRefOnTheWire() {
        let ref = WatchDoseRef(medicationID: "m1", slot: Self.at(8))
        let action = WatchAction(kind: .markIntake(intakeId: "r", status: .taken, at: Self.at(8)), ownerHash: "a", dose: ref)
        let data = WatchTransport.encode(action: action)
        #expect(WatchTransport.decodeAction(data) == action)
        #expect(WatchTransport.decodeAction(WatchTransport.encode(action: .logMood(score: 3, at: Self.at(8))))?.dose == nil)
    }

    @Test("the request for data is no action and no snapshot")
    func refreshRequest() {
        let request = WatchTransport.refreshRequest()
        #expect(WatchTransport.isRefreshRequest(request))
        #expect(WatchTransport.decodeAction(request) == nil)
        #expect(WatchTransport.decodeSnapshot(request) == nil)
    }
}
