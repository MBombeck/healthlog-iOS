import Foundation

// #364, #366 — which day the today list is of, what the day before
// left behind, and one write per dose at a time.

// MARK: - The day of the list

extension MedicationsStore {
    /// The account's calendar day now, the key today's list is cached under.
    var accountDayKey: String {
        MedicationDayKey.string(timeZone: profileTimeZone)
    }

    /// Whether the rows on hand are today's list as the server (or its cached
    /// answer) gave it. A row a tap adds before the list is there does not
    /// make one, and neither does a stamp the server confirms after midnight.
    var hasListOfToday: Bool {
        contract.todayListDay == accountDayKey
    }

    /// The list on hand was read on another day.
    var hasListOfAnotherDay: Bool {
        contract.todayListDay != nil && !hasListOfToday
    }

    /// Today's rows go to disk under today's key only when they are today's
    /// list: a mark after midnight, or before the list is there, must not
    /// leave a short list behind as the day's.
    func writeTodayThrough(_ swr: SWRCoordinator) async {
        guard hasListOfToday else { return }
        await swr.writeThrough(todayIntakesKey, value: todayIntakes)
    }

    /// The end of a load: what its answer about today left open.
    func settleToday() async {
        await rereadDroppedToday()
        await recheckDayBefore()
    }

    /// An answer for today that a mark outran was dropped, and there was no
    /// list before it: the day is read once more, after the running marks.
    private func rereadDroppedToday() async {
        guard contract.droppedTodayAnswer else { return }
        contract.droppedTodayAnswer = false
        guard !hasListOfToday else { return }
        await runningMarksSettled()
        await load(force: true)
    }
}

// MARK: - The day before

/// One account day's rows, as this phone last knew them.
struct DoseListOfDay: Codable, Equatable {
    let day: String
    var rows: [MedicationIntake]
    /// When the rows last matched the server; `nil` when none were read.
    let asOf: Date?
    /// Later answers about single rows, by row id
    /// (``MedicationsStore/recheckDayBefore(now:)``).
    var checked: [String: Date] = [:]

    func asOf(of row: MedicationIntake) -> Date? {
        checked[row.id] ?? asOf
    }
}

/// **#366 — today's list and the one before, over a restart.** A process
/// that ended before midnight knew a late dose as taken; the next one did
/// not, and named it as open. Ids and times only, like
/// ``ResolvedBeyondTodayLedger``. Logout clears it with the account.
struct DoseDayLedger {
    static let defaultsKey = "hl.medications.doseDays"

    struct Days: Codable, Equatable {
        var today: DoseListOfDay?
        var before: DoseListOfDay?
    }

    var defaults: UserDefaults = .standard

    func read() -> Days {
        defaults.data(forKey: Self.defaultsKey).flatMap { try? JSONDecoder().decode(Days.self, from: $0) } ?? Days()
    }

    func write(_ days: Days) {
        guard let data = try? JSONEncoder().encode(days) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    func clear() {
        defaults.removeObject(forKey: Self.defaultsKey)
    }
}

extension MedicationsStore {
    /// A dose of the day before, and when its state last matched the server.
    struct EarlierDose: Equatable {
        let intake: MedicationIntake
        /// `nil` when this phone only knows the dose from the plan.
        let asOf: Date?
    }

    /// A list of another day replaces the one on hand: the rows it had are
    /// kept, as far as they are known now. An evening dose is open past
    /// midnight, and one that was taken must not come back as open. Called
    /// before the new list moves the instant the old one is held against.
    func keepDayBefore(newList day: String) {
        adoptDoseDays()
        guard let before = contract.todayListDay, before != day, contract.dayBefore?.day != before else { return }
        contract.dayBefore = DoseListOfDay(day: before, rows: rowsToKeep(), asOf: doseConfirmation.asOf)
    }

    /// Writes both lists down, on every change of the doses.
    func keepDoseDays() {
        guard let ledger = contract.doseDays else { return }
        adoptDoseDays()
        let stored = ledger.read()
        guard let day = contract.todayListDay else {
            return ledger.write(DoseDayLedger.Days(today: stored.today, before: contract.dayBefore ?? stored.before))
        }
        // A list of the last process nobody took over yet stays: until the
        // account's zone is known, "yesterday" may be another day.
        let kept = [stored.today, stored.before].compactMap(\.self).first { $0.day != day }
        ledger.write(DoseDayLedger.Days(
            today: DoseListOfDay(day: day, rows: rowsToKeep(), asOf: doseConfirmation.asOf), before: contract.dayBefore ?? kept
        ))
    }

    /// Before the day before is first read or replaced: what the last process
    /// knew of it. Looked for once per day it could be, not once per process:
    /// the first call may come before the account's zone is known.
    private func adoptDoseDays(now: Date = .now) {
        guard contract.dayBefore == nil, let ledger = contract.doseDays,
              let yesterday = dayBefore(now)?.key, contract.adoptedDoseDays != yesterday,
              // This process read that day itself: ``keepDayBefore(newList:)``.
              contract.todayListDay != yesterday else { return }
        contract.adoptedDoseDays = yesterday
        let days = ledger.read()
        contract.dayBefore = [days.today, days.before].compactMap(\.self).first { $0.day == yesterday }
    }

    /// Today's rows as they may be kept. A take or skip the server has not
    /// got yet is open here: the ledger speaks for it while it waits, and
    /// takes its word back when the write is given up.
    private func rowsToKeep() -> [MedicationIntake] {
        let waiting = ledgerDoses.filter(\.isAwaitingUpload)
        return todayIntakes.map { row in
            guard row.status == .taken || row.status == .skipped,
                  runningMarks[row.id] != nil || waiting
                  .contains(where: { $0.isSameSlot(medicationId: row.medicationId, slotAt: row.slotAt) }) else { return row }
            return Self.reopenedRow(row, now: .now)
        }
    }

    /// What the ledger learned about the day before, kept before a fresh
    /// answer about today cuts it. Not what still waits in the outbox.
    func foldDayBefore() {
        guard var before = contract.dayBefore else { return }
        before.rows = foldedDayBefore(by: ledgerDoses.filter { !$0.isAwaitingUpload })
        contract.dayBefore = before
    }

    /// A take of the day before was undone on this device.
    func reopenDayBefore(medicationId: String, slotAt: Date) {
        adoptDoseDays()
        guard var before = contract.dayBefore else { return }
        before.rows = before.rows.map { row in
            guard row.isDose(of: medicationId, at: slotAt) else { return row }
            return MedicationIntake(id: row.id, medicationId: medicationId, scheduledAt: row.scheduledAt, status: .pending)
        }
        contract.dayBefore = before
    }

    /// An entry written just before the rows were read counts too: the ledger
    /// keeps whole seconds (``ledgerFlightMargin``).
    private func foldedDayBefore(by entries: [ResolvedDose]) -> [MedicationIntake] {
        guard let before = contract.dayBefore else { return [] }
        let reopenings = resolvedDoseLedger.reopenings()
        return before.rows.flatMap { row in
            Self.foldingResolvedDoses(
                entries, into: [row], asOf: before.asOf(of: row).map(Self.ledgerCutoff(freshAt:)), reopenings: reopenings
            )
        }
    }

    /// The account day before the one of `now`.
    private func dayBefore(_ now: Date) -> (key: String, span: Range<Date>)? {
        let calendar = WatchSnapshot.dayCalendar(accountTimeZone: profileTimeZone)
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: -1, to: today) else { return nil }
        return (MedicationDayKey.string(for: start, timeZone: profileTimeZone), start ..< today)
    }

    /// Whether a list says which doses of that day are done: today's and later
    /// ones, and the day before's where it was read.
    func knowsDoses(ofDayAt slot: Date, now: Date) -> Bool {
        adoptDoseDays()
        guard let before = dayBefore(now), slot < before.span.upperBound else { return true }
        return before.span.contains(slot) && contract.dayBefore?.day == before.key
    }

    /// The doses of the last account day before today, as known now: the rows
    /// of its list, and the doses of the plan still in their time that no row
    /// stands for, where the server makes no rows or no list was read.
    func dosesOfDayBefore(now: Date) -> [EarlierDose] {
        adoptDoseDays()
        guard let day = dayBefore(now) else { return [] }
        let entries = ledgerDoses
        let list = contract.dayBefore.flatMap { $0.day == day.key ? $0 : nil }
        let rows = foldedDayBefore(by: entries).filter { day.span.contains($0.slotAt) }
        let known = rows.map { EarlierDose(intake: $0, asOf: contract.dayBefore?.asOf(of: $0)) }
        guard list?.asOf == nil || derivedIntakeSynthesisEnabledProvider() else { return known }
        let planned = WatchSnapshot.plannedDoses(
            medications: medications, in: day.span, now: now, timeZone: profileTimeZone
        ).filter { planned in !rows.contains { $0.isDose(of: planned.medicationId, at: planned.slotAt) } }
        return known + Self.foldingResolvedDoses(entries, into: planned, asOf: list?.asOf).map { EarlierDose(intake: $0, asOf: list?.asOf) }
    }

    /// Yesterday's doses that are still open. How far each can be trusted is
    /// the surface's to say, by its ``EarlierDose/asOf``: one left out here
    /// would be gone without a word.
    func openDosesOfDayBefore(now: Date = .now) -> [EarlierDose] {
        dosesOfDayBefore(now: now).filter { dose in
            let row = dose.intake
            return row.status != .taken && row.status != .skipped && row.status != .unknown
                && !beyondToday.slots.contains { row.isDose(of: $0.medicationId, at: $0.scheduledAt) }
        }
    }

    /// **P3** — slots of other days that need no dose any more, as rows the
    /// widgets' rules can read: a weekly dose taken on Saturday for Sunday,
    /// and yesterday's late dose. Never counted; they only keep a surface
    /// from naming the dose.
    func resolvedDosesOfOtherDays(now: Date = .now) -> [MedicationIntake] {
        adoptStoredResolvedSlots(now: now)
        let slots = plannerResolvedSlots.map {
            MedicationIntake(
                id: "slot:\($0.medicationId):\(Int($0.scheduledAt.timeIntervalSince1970))",
                medicationId: $0.medicationId, scheduledAt: $0.scheduledAt, status: $0.wasTaken == true ? .taken : .skipped
            )
        }
        return slots + dosesOfDayBefore(now: now).map(\.intake).filter { $0.status == .taken || $0.status == .skipped }
    }
}

// MARK: - The day before, asked again

extension MedicationsStore {
    /// **#366** — no list names yesterday's late dose any more once the
    /// day has turned, so a take on the web would never be heard of. While
    /// such a dose is in its time, every load asks the server about its slot,
    /// for a daily medication too. A failed read leaves its age as it is.
    func recheckDayBefore(now: Date = .now) async {
        guard let sessionLease = captureAuthenticatedSessionLease(), let day = dayBefore(now) else { return }
        let due = openDosesOfDayBefore(now: now).filter { dose in
            guard let until = medications.first(where: { $0.id == dose.intake.medicationId }).map({
                WatchSnapshot.takeableUntil(dose.intake, medication: $0, now: now, timeZone: profileTimeZone)
            }), now <= until else { return false }
            guard let asOf = dose.asOf, asOf >= dose.intake.slotAt else { return true }
            return now.timeIntervalSince(asOf) > Self.doseConfirmationWindow
        }.map(\.intake)
        guard !due.isEmpty else { return }
        let before = contract.dayBefore
        let answers = await slotAnswers(for: Set(due.map(\.medicationId)).sorted(), from: day.span.lowerBound, to: now)
        // A take, an undo or another midnight meanwhile: the next load asks.
        guard authenticatedEffectIsCurrent(sessionLease), contract.dayBefore == before else { return }
        var list = before.flatMap { $0.day == day.key ? $0 : nil } ?? DoseListOfDay(day: day.key, rows: [], asOf: nil)
        for row in due {
            guard let answer = answers.first(where: { row.isDose(of: $0.medicationId, at: $0.slotAt) }) else { continue }
            let settled = answer.outcome.map {
                Self.resolved(row, by: ResolvedDose(medicationId: row.medicationId, slotAt: row.slotAt, outcome: $0))
            } ?? row
            if let index = list.rows.firstIndex(where: { $0.id == row.id }) {
                list.rows[index] = settled
            } else {
                list.rows.append(settled)
            }
            list.checked[row.id] = now
        }
        guard !list.checked.isEmpty, list != before else { return }
        contract.dayBefore = list
        onIntakesDidChange?()
    }

    /// What the server says about one slot; `outcome` is `nil` for an open one.
    struct SlotAnswer {
        let medicationId: String
        let slotAt: Date
        let outcome: MedicationIntakeOutcome?

        /// `nil` for a word this build does not know: it says nothing.
        init?(medicationId: String, slotAt: Date, state: String) {
            switch state.lowercased() {
            case "taken", "taken_on_time", "taken_late": outcome = .taken
            case "skipped": outcome = .skipped
            case "upcoming", "due", "overdue", "missed": outcome = nil
            default: return nil
            }
            self.medicationId = medicationId
            self.slotAt = slotAt
        }
    }

    /// The slots of `medicationIDs`, from the route
    /// ``refreshResolvedSlotsBeyondToday(for:force:now:)`` reads.
    func slotAnswers(for medicationIDs: [String], from: Date, to: Date) async -> [SlotAnswer] {
        if ResolvedSlotsRoute.isOpen(defaults: beyondToday.routeDefaults) {
            do {
                return try await repo.resolvedSlots().medications.flatMap { medication in
                    medication.slots.compactMap {
                        SlotAnswer(medicationId: medication.medicationId, slotAt: $0.slotInstant, state: $0.state)
                    }
                }
            } catch HLError.server {
                // The route is not there after all: read per medication.
            } catch {
                return []
            }
        }
        var answers: [SlotAnswer] = []
        for medicationId in medicationIDs {
            guard let ledger = try? await repo.doseHistory(medicationID: medicationId, from: from, to: to) else { continue }
            answers += ledger.rows.filter { $0.kind == "slot" }.compactMap {
                SlotAnswer(medicationId: medicationId, slotAt: $0.at, state: $0.stateRaw ?? $0.statusRaw)
            }
        }
        return answers
    }
}

// MARK: - One write per dose

/// A mark whose write is under way.
struct RunningMark {
    /// What it writes, `nil` when the caller did not say.
    let status: IntakeStatus?
    /// Marks of the same dose that wait for its outcome.
    var waiting: [CheckedContinuation<MedicationsStore.WriteOutcome?, Never>] = []
}

extension MedicationsStore {
    /// `true` while a mark for `intakeId` is awaiting its network
    /// round-trip. Views observe this (`@Observable`) to disable a row's
    /// Genommen / Übersprungen / Snooze controls so a rapid second tap
    /// can't fire a duplicate `record` / `recordFromReminder`.
    public func isMarking(intakeId: String) -> Bool {
        runningMarks[intakeId] != nil
    }

    /// Claim the in-flight slot for `intakeId`. Returns `false` when a
    /// mark for the same id is already pending — the caller must then
    /// short-circuit (coalesce the duplicate tap). The check-and-insert
    /// runs synchronously on the MainActor, so two taps in the same run
    /// loop can never both win the claim.
    func beginMark(_ intakeId: String, status: IntakeStatus? = nil) -> Bool {
        guard runningMarks[intakeId] == nil else { return false }
        runningMarks[intakeId] = RunningMark(status: status)
        return true
    }

    /// Release the in-flight slot once the network attempt has settled
    /// (success, queued, or failed — all paths must clear it). Marks of the
    /// same dose that waited get `outcome` (``claimMark(_:status:)``).
    func endMark(_ intakeId: String, outcome: WriteOutcome? = nil) {
        let waiting = runningMarks.removeValue(forKey: intakeId)?.waiting ?? []
        waiting.forEach { $0.resume(returning: outcome) }
    }

    enum MarkClaim {
        /// The dose is ours to write; ``endMark(_:outcome:)`` releases it.
        case claimed
        /// The write under way said the same, and this is how it ended.
        case settled(WriteOutcome)
    }

    /// **P1** — one write per dose at a time. A second mark that says the
    /// same as the running one is that one's outcome, not a success of its
    /// own. One that says something else waits and is then written: "taken"
    /// after "later" used to be swallowed and answered as saved.
    func claimMark(_ intakeId: String, status: IntakeStatus) async -> MarkClaim {
        while !beginMark(intakeId, status: status) {
            let running = runningMarks[intakeId]?.status
            let outcome = await markSettled(intakeId)
            if running == status, let outcome { return .settled(outcome) }
        }
        return .claimed
    }

    /// The outcome of the write under way for `intakeId`, once it ends.
    /// `nil` when there is none, or when a sign-out ended it.
    private func markSettled(_ intakeId: String) async -> WriteOutcome? {
        guard runningMarks[intakeId] != nil else { return nil }
        return await withCheckedContinuation { runningMarks[intakeId]?.waiting.append($0) }
    }

    private func runningMarksSettled() async {
        while let intakeId = runningMarks.keys.first {
            _ = await markSettled(intakeId)
        }
    }
}

extension MedicationIntake {
    /// The canonical slot where the server sent one.
    var slotAt: Date {
        doseState?.slotInstant ?? scheduledAt
    }

    func isDose(of medicationId: String, at slot: Date) -> Bool {
        self.medicationId == medicationId && abs(slotAt.timeIntervalSince(slot)) <= ResolvedReminderPlan.driftTolerance
    }
}
