import Foundation

/// **Build 6.1 — free / back-dated intake logging.** Split out of
/// `MedicationsStore+IntakeMutations.swift` so that file stays under SwiftLint's
/// `file_length` ceiling (pure code movement, no behaviour change).
public extension MedicationsStore {
    /// Log a free, back-datable intake for `medicationId` — the "ich habe eine
    /// Dosis genommen/ausgelassen, trage sie nach"-flow that does NOT need a
    /// pending slot row. Routes to `MedicationsRepository.logIntake`
    /// (`POST /api/medications/{id}/intake`, idempotency + outbox).
    ///
    /// Optimistic-write contract mirrors the other mark paths:
    /// - `.success` — the server (or mirror) accepted; the today-intakes key is
    ///   invalidated so the next observe pulls the canonical row (the logged
    ///   dose may or may not fall on today), and the card compliance snapshot
    ///   for the medication is refreshed.
    /// - `.queued` — a retriable network error; the repo durably enqueued the
    ///   exact wire body on the outbox (replays on next reachability).
    /// - `.failed` — a non-retriable server error (typically a 422 schema/slot
    ///   reject); surfaced on `error` for the caller to render inline.
    ///
    /// `takenAt` is the back-datable administration instant (ignored on a skip);
    /// `scheduledFor` defaults to `takenAt` server-side when nil. `doseTaken` is
    /// the optional actual-dose deviation; `forceSlotInstant` an optional
    /// late-take pin onto a real slot anchor; `extraDose` the person's choice
    /// of an extra dose outside the plan (server 1.49.0).
    ///
    /// The slot it resolves is the one the answer names (`slotInstant`), not
    /// the one the write named: an extra dose resolves none.
    @discardableResult
    func logIntakeFree(
        medicationId: String,
        takenAt: Date,
        skipped: Bool,
        scheduledFor: Date? = nil,
        doseTaken: String? = nil,
        injectionSite: InjectionSite? = nil,
        forceSlotInstant: Date? = nil,
        extraDose: Bool = false
    ) async -> WriteOutcome {
        guard let sessionLease = captureAuthenticatedSessionLease() else { return .failed(.canceled) }
        let namesNone = !skipped && !extraDose && scheduledFor == nil && forceSlotInstant == nil
        do {
            let answer = try await repo.logIntakeReturningSlot(
                medicationId: medicationId,
                scheduledFor: scheduledFor,
                takenAt: takenAt,
                skipped: skipped,
                doseTaken: doseTaken,
                injectionSite: injectionSite,
                forceSlotInstant: forceSlotInstant,
                extraDose: extraDose,
                plannedSlot: namesNone ? certainSlot(medicationId: medicationId, takenAt: takenAt) : nil
            )
            let written = answer.intake
            try sessionLease.requireCurrent()
            // The logged dose may land on today or a past day; invalidate the
            // today key (pull the canonical row on next observe) + the intake
            // aggregates rather than optimistically patching a possibly-off-day
            // row into `todayIntakes`.
            if let swr {
                await swr.invalidate([todayIntakesKey] + intakeSiblingKeys)
                try sessionLease.requireCurrent()
            }
            // D3 #4: the answer names the slot the row is on (`slotInstant`),
            // which may be another day's; silence that slot's reminder and
            // alarm now. An extra dose names none. A server before 1.49.0
            // names nothing: then the row's `scheduledFor` stands for a write
            // that named a slot, and the window read below decides the rest.
            if written.status == .taken || written.status == .skipped,
               let slotAt = Self.resolvedSlot(
                   answered: answer.slot,
                   namedSlot: scheduledFor != nil || forceSlotInstant != nil,
                   rowScheduledAt: written.scheduledAt
               )
            {
                noteResolvedSlot(medicationId: medicationId, slotAt: slotAt)
            }
            refreshResolvedSlotsAfterWrite(medicationId: medicationId)
            await refreshCardComplianceSnapshot(for: medicationId, sessionLease: sessionLease)
            try sessionLease.requireCurrent()
            return .success
        } catch let err as HLError {
            guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
            error = IntakeWriteRefusal.explained(err)
            guard err.shouldPersistToOutbox else { return .failed(err) }
            await noteQueuedTake(medicationId: medicationId, sessionLease: sessionLease)
            return .queued
        } catch let already as MedicationAlreadyTaken {
            // #191: the slot already held a take; nothing was written.
            guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
            error = already.notice
            return .failed(already.notice)
        } catch {
            guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
            let wrapped = HLError.unknown(String(describing: error))
            self.error = wrapped
            return .failed(wrapped)
        }
    }
}

/// **#191 (final) — the slots the intake form offers come from the server.**
///
/// `GET /api/medications/{id}/dose-history` over the chosen day in the
/// account's zone lists exactly the slots the server will accept, cadence
/// (weekdays, every N weeks, rolling) included. The form offers those and
/// nothing else, so an off day never offers "counts for the 08:00 dose".
extension MedicationsStore {
    /// The open slots of `day` for `medicationId`; `nil` when the ledger
    /// could not be read, which is not the same as a day without doses
    /// (``IntakeSlotAttribution/DayRead``). The hours before and after the day
    /// are read too: a dose shortly past midnight is mostly the evening's
    /// (``IntakeSlotAttribution/inReach(_:of:calendar:)``).
    func daySlots(
        medicationId: String, day: Date, offersEarlier: Bool = ServerFeatureKeys.isOpen(.doseHistoryEarlierSlots)
    ) async -> [IntakeSlotAttribution.DaySlot]? {
        let calendar = MedicationDueRule.calendar(timeZone: profileTimeZone)
        guard let window = IntakeSlotAttribution.window(for: day, calendar: calendar) else { return nil }
        guard let ledger = try? await repo.doseHistory(
            medicationID: medicationId,
            from: window.lowerBound,
            to: window.upperBound,
            earlierSlots: offersEarlier
        ) else { return nil }
        let medication = medications.first { $0.id == medicationId }
        let slots = IntakeSlotAttribution.openDaySlots(ledger, addedAt: medication?.createdAt)
        guard let medication else { return slots }
        return Self.yieldingAfterTheirTime(slots, before: calendar.startOfDay(for: day), of: medication, timeZone: profileTimeZone)
    }

    /// The evening before goes first only while its dose can still be taken,
    /// the rule of the card (``MedicationTapDose``): of 07:00 and 23:00 the
    /// form meant last evening's at five in the morning, the card today's.
    nonisolated static func yieldingAfterTheirTime(
        _ slots: [IntakeSlotAttribution.DaySlot], before today: Date, of medication: Medication, timeZone: TimeZone
    ) -> [IntakeSlotAttribution.DaySlot] {
        slots.map { slot in
            guard slot.instant < today else { return slot }
            let row = MedicationIntake(
                id: MedicationIntake.synthesizedPlaceholderID(medicationId: medication.id, scheduledAt: slot.instant),
                medicationId: medication.id, scheduledAt: slot.instant, status: .pending
            )
            let end = MedicationLiveActivityPlan.missedAfter(row, medication: medication, now: slot.instant, timeZone: timeZone)
            var slot = slot
            slot.yieldsFrom = min(slot.yieldsFrom ?? end, end)
            return slot
        }
    }

    /// What the form knows of `day`. A medication without dose times has none
    /// to ask for; every other read gets two seconds, so an entry offline is
    /// not held up.
    func dayRead(for medication: Medication, day: Date) async -> IntakeSlotAttribution.DayRead {
        guard IntakeSlotAttribution.offersSkip(for: medication) else { return .known([]) }
        return await daySlotsInTime(medicationId: medication.id, day: day).map { .known($0) } ?? .unknown
    }

    /// ``daySlots(medicationId:day:)``, `nil` past two seconds.
    private func daySlotsInTime(medicationId: String, day: Date) async -> [IntakeSlotAttribution.DaySlot]? {
        let read = _Concurrency.Task { @MainActor [weak self] in
            await self?.daySlots(medicationId: medicationId, day: day)
        }
        // Past two seconds the read is cancelled; a cancelled read is `nil`.
        let deadline = _Concurrency.Task {
            try? await _Concurrency.Task.sleep(for: .seconds(2))
            read.cancel()
        }
        let slots = await read.value
        deadline.cancel()
        return slots
    }
}

// MARK: - A take without a connection

extension MedicationsStore {
    /// The dose a take is for that the form could not name offline, by the
    /// plan and what this phone knows is done; `nil` in any doubt, and the
    /// reminder stays. In doubt it is without today's list, for a plan it reads
    /// only in part, for a day whose doses it does not know, for a take from
    /// before the medication was added and next to another take that waits for
    /// its dose.
    func certainSlot(medicationId: String, takenAt: Date, now: Date = .now) -> Date? {
        guard hasListOfToday, let listed = medications.first(where: { $0.id == medicationId }),
              !contract.takesWithoutSlot.contains(where: { $0.medicationId == medicationId && !$0.isExtra }) else { return nil }
        return Self.certainSlot(
            of: settlingNextDose(of: [listed], now: now).first ?? listed, takenAt: takenAt, rows: todayIntakes,
            settled: settledDoses(now: now), timeZone: profileTimeZone, now: now
        ) { knowsDoses(ofDayAt: $0, now: now) }
    }

    /// The pure part: `medication` as ``settlingNextDose(of:now:)`` hands it
    /// out, `rows` today's list, `isKnown` whether the doses of a slot's day
    /// are known.
    nonisolated static func certainSlot(
        of medication: Medication, takenAt: Date, rows: [MedicationIntake], settled: [MedicationSettledDose],
        timeZone: TimeZone, now: Date, isKnown: (Date) -> Bool
    ) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard !medication.asNeeded, medication.schedule.entries.allSatisfy({ $0.unreadRule == nil }),
              takenAt >= medication.createdAt ?? .distantPast,
              let window = IntakeSlotAttribution.window(for: takenAt, calendar: calendar) else { return nil }
        let context = MedicationRecurrenceEngine.Context(medication: medication, timeZone: timeZone, now: now)
        let planned = medication.schedule.entries.flatMap { entry in
            MedicationRecurrenceEngine.occurrences(in: window, entry: entry, context: context).map(\.at)
        }.filter { MedicationLiveActivityPlan.isOwed(fire: $0, medication: medication) }
        let listed = rows.filter {
            $0.medicationId == medication.id && $0.status != .taken && $0.status != .skipped && window.contains($0.slotAt)
        }.map(\.slotAt)
        let open = Set(planned + listed).filter {
            !MedicationNextDose.isSettled($0, of: medication, by: settled, timeZone: timeZone, now: now)
        }.sorted().map { instant in
            let clock = calendar.dateComponents([.hour, .minute], from: instant)
            return IntakeSlotAttribution.DaySlot(instant: instant, time: TimeOfDay(hour: clock.hour ?? 0, minute: clock.minute ?? 0))
        }
        let slots = IntakeSlotAttribution.inReach(open, of: takenAt, calendar: calendar)
        guard slots.allSatisfy({ isKnown($0.instant) }) else { return nil }
        return IntakeSlotAttribution.certainSlot(takenAt: takenAt, openSlots: yieldingAfterTheirTime(
            slots, before: calendar.startOfDay(for: takenAt), of: medication, timeZone: timeZone
        ))
    }

    /// The take waits. A dose it stands for was announced with the write
    /// (``OwnDoseWrite``); one without a dose still moves a rolling plan on,
    /// and its reminders and alarms with it.
    private func noteQueuedTake(medicationId: String, sessionLease: AuthenticatedSessionLease) async {
        await readWaitingDoses(sessionLease: sessionLease)
        guard authenticatedEffectIsCurrent(sessionLease) else { return }
        onIntakesDidChange?()
        let isRolling = medications.first { $0.id == medicationId }?.schedule.entries.contains {
            if case .rolling = $0.cadence { true } else { false }
        } ?? false
        if isRolling { reconcileSpeziSchedulerIfAvailable() }
    }
}

extension MedicationsStore {
    /// The slot a single-route answer resolved: the one it names, none for
    /// an extra dose, and for an answer that says nothing the row's
    /// `scheduledFor` when the write named a slot.
    nonisolated static func resolvedSlot(
        answered: IntakeAnsweredSlot,
        namedSlot: Bool,
        rowScheduledAt: Date
    ) -> Date? {
        answered.resolved(sent: namedSlot ? rowScheduledAt : nil)
    }
}

// MARK: - D3 #3 / #4: day slots and other days' resolved slots

/// The effects of `MedicationsStore+ResolvedBeyondToday.swift` (the pure
/// parts live there): the slot a write answered with, the `dose-history`
/// window read behind the session lease, and the ad-hoc tap's day slots.
extension MedicationsStore {
    /// The slot a write answered with (`scheduledFor` of the row, the
    /// canonical slot instant), noted before the window read confirms it.
    func noteResolvedSlot(medicationId: String, slotAt: Date) {
        let slot = MedicationReminderCompletion.ResolvedSlot(medicationId: medicationId, scheduledAt: slotAt, notedAt: .now)
        beyondToday.notedAt[slot] = slot.notedAt
        guard !beyondToday.slots.contains(slot) else { return }
        beyondToday.slots.append(slot)
        onIntakesDidChange?()
    }

    /// The slot a bulk answer names (`slotInstant`), which may be another
    /// day's: silenced at once. Only for a medication whose window read
    /// follows, which also takes the note back after an undo.
    func noteAnsweredSlot(_ answered: IntakeAnsweredSlot?, medicationId: String) {
        guard case let .slot(slotAt)? = answered,
              let medication = medications.first(where: { $0.id == medicationId }),
              Self.needsResolvedWindow(medication) else { return }
        noteResolvedSlot(medicationId: medicationId, slotAt: slotAt)
    }

    /// Reads the window after the app's own write for `medicationId`.
    func refreshResolvedSlotsAfterWrite(medicationId: String) {
        guard let medication = medications.first(where: { $0.id == medicationId }),
              Self.needsResolvedWindow(medication) else { return }
        _Concurrency.Task { @MainActor [weak self] in
            await self?.refreshResolvedSlotsBeyondToday(for: [medicationId], force: true)
        }
    }

    /// Reads the window for `medicationIDs` (throttled unless `force`) and
    /// runs `onIntakesDidChange` when the resolved set changed. A failed read
    /// keeps what was known.
    func refreshResolvedSlotsBeyondToday(for medicationIDs: [String], force: Bool = false, now: Date = .now) async {
        guard let sessionLease = captureAuthenticatedSessionLease() else { return }
        let due = medicationIDs.filter { medicationId in
            guard !force, let readAt = beyondToday.readAt[medicationId] else { return true }
            return now.timeIntervalSince(readAt) >= Self.resolvedWindowThrottle
        }
        guard !due.isEmpty else { return }
        // Contract §3.4: one request for every medication, behind its key.
        if ResolvedSlotsRoute.isOpen(defaults: beyondToday.routeDefaults) {
            switch await readResolvedSlotsRoute(for: due, now: now, sessionLease: sessionLease) {
            case .applied, .keptKnown: return
            case .refused: break // the route is not there after all: read per medication
            }
        }
        var changed = false
        for medicationId in due {
            guard let ledger = try? await repo.doseHistory(
                medicationID: medicationId,
                from: now.addingTimeInterval(-Self.resolvedWindowLookBack),
                to: now.addingTimeInterval(Self.resolvedWindowLookAhead)
            ) else { continue }
            guard authenticatedEffectIsCurrent(sessionLease) else { return }
            beyondToday.readAt[medicationId] = now
            let fresh = Self.resolvedSlots(inLedger: ledger.rows, medicationId: medicationId)
            let others = beyondToday.slots.filter { $0.medicationId != medicationId }
            let next = others + fresh
            if Set(next) != Set(beyondToday.slots) { changed = true }
            beyondToday.slots = next
        }
        if changed { onIntakesDidChange?() }
    }

    private enum ResolvedSlotsRouteRead {
        /// The window was read and applied.
        case applied
        /// The read failed on the way (offline, signed out): what was known stays.
        case keptKnown
        /// The server refused the route (404 on a server without it).
        case refused
    }

    /// Reads the window for `medicationIDs` from `resolved-slots` in one
    /// request and runs `onIntakesDidChange` when the resolved set changed.
    private func readResolvedSlotsRoute(
        for medicationIDs: [String],
        now: Date,
        sessionLease: AuthenticatedSessionLease
    ) async -> ResolvedSlotsRouteRead {
        let window: ResolvedSlotsWindow
        do {
            window = try await repo.resolvedSlots()
        } catch let err as HLError {
            if case .server = err { return .refused }
            return .keptKnown
        } catch {
            return .keptKnown
        }
        guard authenticatedEffectIsCurrent(sessionLease) else { return .keptKnown }
        let read = Set(medicationIDs)
        let fresh = medicationIDs.flatMap { medicationId in
            window.medications.filter { $0.medicationId == medicationId }.flatMap(\.slots).filter(\.isResolved).map {
                MedicationReminderCompletion.ResolvedSlot(
                    medicationId: medicationId, scheduledAt: $0.slotInstant, wasTaken: $0.state.lowercased() == "taken"
                )
            }
        }
        for medicationId in medicationIDs {
            beyondToday.readAt[medicationId] = now
        }
        let next = beyondToday.slots.filter { !read.contains($0.medicationId) } + fresh
        let changed = Set(next) != Set(beyondToday.slots)
        beyondToday.slots = next
        if changed { onIntakesDidChange?() }
        return .applied
    }

    // MARK: - D3 #3

    /// Today's open slots for an ad-hoc tap, as the server counts them; `nil`
    /// when the read fails or takes longer than two seconds, so a tap offline
    /// is not held up.
    func adHocDaySlots(for medication: Medication, now: Date = .now) async -> [IntakeSlotAttribution.DaySlot]? {
        guard !medication.asNeeded,
              medication.schedule.entries.contains(where: { $0.cadence != .asNeeded }) else { return nil }
        return await daySlotsInTime(medicationId: medication.id, day: now).map {
            IntakeSlotAttribution.inReach($0, of: now, calendar: MedicationDueRule.calendar(timeZone: profileTimeZone))
        }
    }
}
