import Foundation
@testable import HealthLog
import Testing

// Server 1.50 (#205), the small alignments of the medication page with
// the web's: the menu in the bar, the adherence figure from the server's long
// window, the Today card with every dose, and the next dose from the server.
// Each one falls back to what the page did before when the server sends less.

@Suite("Server 1.50: medication page aligned with the web")
@MainActor
struct MedicationDetail150Tests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func medication(
        active: Bool = true,
        nextDueAt: Date? = nil,
        nextDueOverdue: Bool? = nil,
        canEnd: Bool? = nil,
        canStart: Bool? = nil,
        times: [TimeOfDay] = []
    ) -> Medication {
        var medication = Medication(
            id: "m", name: "Substanz A", dose: "5 mg", schedule: MedicationSchedule(times: times),
            active: active, nextDueAt: nextDueAt, nextDueOverdue: nextDueOverdue
        )
        medication.canEndCourse = canEnd
        medication.canStartCourse = canStart
        return medication
    }

    // MARK: - 1 · The menu

    @Test("the menu and the edit sheet offer the same actions by the same rule")
    func lifecycleOffer() {
        typealias Action = MedicationLifecycleAction
        // An older server: pause and end, no start.
        #expect(Action.offered(for: medication()) == [.pause, .end])
        // The server decides end and start.
        #expect(Action.offered(for: medication(canEnd: false, canStart: false)) == [.pause])
        #expect(Action.offered(for: medication(canEnd: true, canStart: true)) == [.pause, .end, .start])
        // Paused: resume only.
        #expect(Action.offered(for: medication(active: false, canEnd: true, canStart: true)) == [.reactivate])
    }

    @Test("only End asks first; every action has its own words and a symbol")
    func lifecycleWords() {
        typealias Action = MedicationLifecycleAction
        #expect(Action.allCases.filter(\.asksFirst) == [.end])
        #expect(Set(Action.allCases.map(\.titleKey)).count == Action.allCases.count)
        for action in Action.allCases {
            let words = String(localized: String.LocalizationValue(action.titleKey))
            #expect(words != action.titleKey && !action.icon.isEmpty, "\(action)")
        }
    }

    // MARK: - 2 · Adherence from the server's long window

    private static func window(rate: Int, taken: Int, missed: Int) -> ComplianceWindowResult {
        ComplianceWindowResult(totalExpected: taken + missed, taken: taken, skipped: 0, missed: missed, rate: rate, streak: 0)
    }

    private static func payload(display: ComplianceDisplay?) -> MedicationCompliancePayload {
        MedicationCompliancePayload(
            compliance7: window(rate: 100, taken: 7, missed: 0),
            compliance30: window(rate: 75, taken: 3, missed: 1),
            complianceDisplay: display,
            applicable: true
        )
    }

    @Test("the long window decodes with its misses; a block without them still decodes")
    func decodesMissed() throws {
        let json = #"""
        {"shortDays":30,"longDays":90,
         "short":{"rate":100,"taken":4,"expected":4,"missed":0,"streak":4},
         "long":{"rate":92,"taken":11,"expected":12,"missed":1}}
        """#
        let display = try JSONDecoder.hlDefault.decode(ComplianceDisplay.self, from: Data(json.utf8))
        #expect(display.longDays == 90 && display.long.rate == 92 && display.long.missed == 1)
        let older = try JSONDecoder.hlDefault.decode(
            ComplianceDisplay.self,
            from: Data(#"{"shortDays":7,"longDays":30,"short":{"rate":100},"long":{"rate":80}}"#.utf8)
        )
        #expect(older.long.missed == nil)
    }

    @Test("with the display block the figure is long.rate over longDays with long.missed, nothing added up")
    func serverLongWindow() {
        let display = ComplianceDisplay(
            shortDays: 30, longDays: 90,
            short: ComplianceDisplayWindow(rate: 100, taken: 4, expected: 4, streak: 4, missed: 0),
            long: ComplianceDisplayWindow(rate: 92, taken: 11, expected: 12, missed: 1)
        )
        let expected = MedicationDetailStore.ServerAdherence(rate: 92, taken: 11, expected: 12, windowDays: 90, missed: 1)
        #expect(MedicationDetailStore.adherence(from: Self.payload(display: display)) == expected)
    }

    @Test("without the display block (an older server) the figure is compliance30 as before")
    func legacyWindow() {
        #expect(MedicationDetailStore.adherence(from: Self.payload(display: nil)) == .init(rate: 75, taken: 3, expected: 4))
    }

    @Test("the heading names the server's days; the fixed 30 only on the legacy path")
    func heading() {
        typealias Section = ComplianceKPISection
        let ninety = Section.headerTitle(.server(.init(rate: 92, taken: 11, expected: 12, windowDays: 90, missed: 1)))
        let thirty = Section.headerTitle(.server(.init(rate: 92, taken: 11, expected: 12, windowDays: 30, missed: 1)))
        let legacy = Section.headerTitle(.server(.init(rate: 75, taken: 3, expected: 4)))
        #expect(ninety.contains("90") && !ninety.contains("30"))
        #expect(thirty.contains("30"))
        #expect(legacy == String(localized: "med.compliance.section.header"))
        #expect(Section.headerTitle(.pending) == legacy)
    }

    @Test("the sentence says the server's misses; \"N of M\" only from a server without the display block")
    func caption() throws {
        typealias Section = ComplianceKPISection
        let none = try #require(Section.caption(.init(rate: 100, taken: 12, expected: 12, windowDays: 90, missed: 0)))
        let one = try #require(Section.caption(.init(rate: 92, taken: 11, expected: 12, windowDays: 90, missed: 1)))
        let three = try #require(Section.caption(.init(rate: 75, taken: 9, expected: 12, windowDays: 90, missed: 3)))
        let legacy = try #require(Section.caption(.init(rate: 75, taken: 3, expected: 4)))
        #expect(Set([none, one, three, legacy]).count == 4)
        for sentence in [none, one, three] {
            #expect(sentence.contains("90") && !sentence.contains("%") && !sentence.hasPrefix("med."), "\(sentence)")
            // No "11 of 12": the app adds nothing up on this path.
            #expect(!sentence.contains("12"), "\(sentence)")
        }
        #expect(three.contains("3"))
        #expect(legacy == String(format: String(localized: "med.compliance.caption.taken"), 3, 4))
        // `long.missed` is always in the block. A block without it gets no
        // "N of M" made from other fields, only no sentence.
        #expect(Section.caption(.init(rate: 80, taken: 8, expected: 10, windowDays: 30, missed: nil)) == nil)
    }

    @Test("no display block because nothing applies: a record has no section, a mirror without a plan says so")
    func withoutDisplayBlock() {
        typealias Section = ComplianceKPISection
        // The server sends no block for these two, and no figure is painted.
        #expect(!Section.hasContent(.notTracked))
        #expect(Section.hasContent(.notApplicable))
        #expect(!Section.discloses(.notApplicable))
        let line = String(localized: "med.compliance.notApplicable")
        #expect(!line.hasPrefix("med.") && !line.contains("%"))
    }

    // MARK: - 3 · The Today card

    private func row(
        _ id: String, _ offset: TimeInterval, status: IntakeStatus = .pending, state: String? = nil,
        takenLate: Bool = false, takenAt: Date? = nil, medicationId: String = "m"
    ) -> MedicationIntake {
        let slot = base.addingTimeInterval(offset)
        return MedicationIntake(
            id: id, medicationId: medicationId, scheduledAt: slot, takenAt: takenAt, status: status,
            doseState: state.map { ServerDoseState(state: $0, takenLate: takenLate, dueAt: slot, slotInstant: slot) }
        )
    }

    @Test("every dose of this medication today, in slot order; other medications stay out")
    func todayRows() {
        let rows = [
            row("evening", 36000), row("other", 0, medicationId: "x"),
            row("morning", -3600, status: .taken, takenAt: base.addingTimeInterval(-3500)), row("noon", 14400)
        ]
        #expect(MedicationDetailDoseActions.todayDoses(medicationId: "m", todayIntakes: rows).map(\.id) == ["morning", "noon", "evening"])
        #expect(MedicationDetailDoseActions.todayDoses(medicationId: "none", todayIntakes: rows).isEmpty)
    }

    @Test("a row's state is the server's; without one the row's own status says what happened")
    func rowStates() {
        typealias Card = MedicationDetailDoseActions
        #expect(Card.look(for: row("a", -60, state: "taken", takenLate: true), now: base, serverState: true).phase == .takenLate)
        #expect(Card.look(for: row("b", -60, state: "missed"), now: base, serverState: true).phase == .missed)
        #expect(Card.look(for: row("c", -60, status: .taken), now: base, serverState: false).phase == .taken)
        #expect(Card.look(for: row("d", -60, status: .skipped), now: base, serverState: false).phase == .skipped)
        #expect(Card.look(for: row("e", -60, status: .missed), now: base, serverState: false).phase == .missed)
        #expect(Card.look(for: row("f", -60), now: base, serverState: false).phase == .due)
        #expect(Card.look(for: row("g", 60), now: base, serverState: false).phase == .pending)
    }

    @Test("a taken row adds when it was taken; the other rows show the state word alone")
    func rowText() {
        typealias Card = MedicationDetailDoseActions
        let taken = row("t", -3600, status: .taken, takenAt: base.addingTimeInterval(-3000))
        let takenLook = MedicationDoseLook(phase: .taken)
        #expect(Card.stateText(for: taken, look: takenLook) == "\(takenLook.title) \(HLTimeFormat.time(base.addingTimeInterval(-3000)))")
        let skipped = MedicationDoseLook(phase: .skipped)
        #expect(Card.stateText(for: row("s", -60, status: .skipped), look: skipped) == skipped.title)
    }

    @Test("the card stands with nothing open: one sentence for nothing planned, one for nothing left")
    func restingSentence() {
        typealias Card = MedicationDetailDoseActions
        let nonePlanned = Card.restingSentence(rows: [], now: base)
        let done = Card.restingSentence(
            rows: [row("a", -3600, status: .taken, takenAt: base), row("b", -60, status: .skipped)],
            now: base
        )
        #expect(nonePlanned == String(localized: "med.detail.today.noneToday"))
        #expect(done == String(localized: "med.detail.today.nothingOpen"))
        #expect(nonePlanned != done)
        // A row that still waits speaks for itself.
        #expect(Card.restingSentence(rows: [row("a", -3600, status: .taken), row("b", 3600)], now: base) == nil)
        // A missed row is closed for the sentence: nothing is left to wait for.
        #expect(Card.restingSentence(rows: [row("m", -9000, status: .missed)], now: base) == done)
    }

    @Test("the actions act on the dose the server names, among all of today's rows")
    func actedDose() {
        typealias Card = MedicationDetailDoseActions
        let rows = [row("morning", -3600, state: "overdue"), row("evening", 36000, state: "upcoming")]
        let display = ComplianceDisplay(
            shortDays: 7, longDays: 30, short: ComplianceDisplayWindow(rate: 100), long: ComplianceDisplayWindow(rate: 100),
            currentDose: ComplianceCurrentDose(targetAt: base.addingTimeInterval(-3600))
        )
        #expect(Card.currentOpenDose(
            medicationId: "m", todayIntakes: rows, complianceDisplay: display, now: base, serverNamesDose: true
        )?.id == "morning")
        // No current dose on the server: the card stands without actions.
        let resting = ComplianceDisplay(
            shortDays: 7, longDays: 30, short: ComplianceDisplayWindow(rate: 100), long: ComplianceDisplayWindow(rate: 100),
            currentDose: ComplianceCurrentDose(targetAt: nil)
        )
        #expect(Card.currentOpenDose(
            medicationId: "m", todayIntakes: rows, complianceDisplay: resting, now: base, serverNamesDose: true
        ) == nil)
        #expect(Card.offersActions(medication()))
        #expect(!Card.offersActions(medication(active: false)))
    }

    // MARK: - 4 · The next dose in the hero

    private var berlin: TimeZone {
        TimeZone(identifier: "Europe/Berlin") ?? .current
    }

    @Test("the server's nextDueAt wins over the local rule, ahead or flagged as an open overdue slot")
    func nextFromServer() {
        typealias Hero = MedicationHeroSection
        let ahead = base.addingTimeInterval(5 * 3600 + 420)
        let daily = [TimeOfDay(hour: 8, minute: 0)]
        let local = MedicationCard.computeNextDose(medication: medication(times: daily), timeZone: berlin, now: base)
        #expect(local != nil && local != ahead)
        #expect(Hero.nextDose(
            medication: medication(nextDueAt: ahead, times: daily), currentDose: nil, timeZone: berlin, now: base,
            serverNamesDose: false
        ) == ahead)
        let overdue = base.addingTimeInterval(-1800)
        #expect(Hero.nextDose(
            medication: medication(nextDueAt: overdue, nextDueOverdue: true, times: daily), currentDose: nil, timeZone: berlin,
            now: base, serverNamesDose: false
        ) == overdue)
    }

    @Test("a past nextDueAt without the flag is not the next dose: the server's current dose, else the local rule")
    func nextFromCurrentDose() {
        typealias Hero = MedicationHeroSection
        let stale = base.addingTimeInterval(-7200)
        let target = base.addingTimeInterval(9 * 3600)
        let daily = [TimeOfDay(hour: 8, minute: 0)]
        let med = medication(nextDueAt: stale, nextDueOverdue: false, times: daily)
        let current = ComplianceCurrentDose(targetAt: target)
        #expect(Hero.nextDose(medication: med, currentDose: current, timeZone: berlin, now: base, serverNamesDose: true) == target)
        // Without the capability the block's dose is not read.
        let local = MedicationCard.computeNextDose(medication: med, timeZone: berlin, now: base)
        #expect(Hero.nextDose(medication: med, currentDose: current, timeZone: berlin, now: base, serverNamesDose: false) == local)
    }

    @Test("a server that sends neither keeps the local recurrence rule")
    func nextFallsBack() {
        typealias Hero = MedicationHeroSection
        let med = medication(times: [TimeOfDay(hour: 8, minute: 0)])
        let local = MedicationCard.computeNextDose(medication: med, timeZone: berlin, now: base)
        #expect(local != nil)
        #expect(Hero.nextDose(medication: med, currentDose: nil, timeZone: berlin, now: base, serverNamesDose: true) == local)
        #expect(Hero.nextDose(
            medication: med, currentDose: ComplianceCurrentDose(targetAt: nil), timeZone: berlin, now: base, serverNamesDose: true
        ) == local)
        // Nothing scheduled and nothing from the server: no next dose.
        #expect(Hero.nextDose(medication: medication(), currentDose: nil, timeZone: berlin, now: base, serverNamesDose: true) == nil)
    }
}
