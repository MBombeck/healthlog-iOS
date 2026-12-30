import Foundation
#if canImport(Spezi) && canImport(SpeziScheduler)
    @_spi(APISupport) import Spezi
    import SpeziScheduler
#endif

/// Silences the local reminder of a dose the server ledger already resolved.
///
/// A reminder was closed only by its own banner actions. A dose taken in the
/// app, on a widget, a control, the watch, through Siri or on the web left the
/// pending notification in place, so it fired anyway. SpeziScheduler skips
/// completed events when it re-plans its requests, so completing the event of
/// every slot the server reports as taken or skipped, and asking for a refresh,
/// removes exactly those reminders. Nothing here records or computes a dose:
/// the server's today list is the only input.
enum MedicationReminderCompletion {
    /// A slot the server reports as resolved. `Codable` so the slots of
    /// other days can be kept across launches (``ResolvedBeyondTodayLedger``).
    struct ResolvedSlot: Hashable, Codable {
        let medicationId: String
        let scheduledAt: Date
        /// Taken or skipped, `nil` when the source did not say. Not part of
        /// the identity: one slot is one slot, however it was resolved.
        var wasTaken: Bool?

        static func == (lhs: ResolvedSlot, rhs: ResolvedSlot) -> Bool {
            lhs.medicationId == rhs.medicationId && lhs.scheduledAt == rhs.scheduledAt
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(medicationId)
            hasher.combine(scheduledAt)
        }
    }

    /// An open reminder occurrence, reduced to what matching reads.
    struct ReminderEvent: Equatable {
        let index: Int
        let medicationId: String
        let start: Date
        /// The slot the plan gave the reminder; `nil` for a repeating one.
        var plannedSlot: Date?
    }

    /// Covers the drift between the server's slot instant and the reminder's
    /// occurrence start. Small on purpose: two doses of one medication can lie
    /// half an hour apart, and each slot may silence only its own reminder.
    static let driftTolerance: TimeInterval = 5 * 60

    /// Taken or skipped slots in the server's today list. The slot is the
    /// row's `slotInstant` where the server sends one, the same identity every
    /// other dose path reads, else its `scheduledAt`.
    static func resolvedSlots(in intakes: [MedicationIntake]) -> [ResolvedSlot] {
        intakes
            .filter { $0.status == .taken || $0.status == .skipped }
            .map {
                ResolvedSlot(
                    medicationId: $0.medicationId, scheduledAt: $0.doseState?.slotInstant ?? $0.scheduledAt, wasTaken: $0.status == .taken
                )
            }
    }

    /// The slot a banner action (Taken / Skipped) settled: the dose it
    /// named, and no other dose of the medication (bughunt #13).
    static func bannerSlots(medicationId: String, scheduledFor: Date) -> [ResolvedSlot] {
        [ResolvedSlot(medicationId: medicationId, scheduledAt: scheduledFor)]
    }

    /// The events to complete: per slot at most one event of the same
    /// medication, the one that stands for it, within ``driftTolerance``. The
    /// slot the plan gave a reminder counts first, so one planned before a
    /// flight is still found; a repeating one stands for the slot the account's
    /// clock shows when it rings (``MedicationReminderClock/slot(ringing:)``).
    ///
    /// Away from home the slot's own instant is no reminder of it: with doses
    /// at 08:00 and 14:00 and a phone six hours ahead, Berlin's 08:00 is the
    /// moment the 14:00 reminder rings, and matching it silenced that one.
    static func eventsToComplete(
        events: [ReminderEvent],
        slots: [ResolvedSlot],
        deviceTimeZone: TimeZone,
        accountTimeZone: TimeZone
    ) -> [Int] {
        let clock = MedicationReminderClock(account: accountTimeZone, device: deviceTimeZone)
        var taken = Set<Int>()
        let named = events.map { (event: $0, slot: $0.plannedSlot ?? clock.slot(ringing: $0.start)) }
        for slot in slots {
            let pick = named
                .filter { $0.event.medicationId == slot.medicationId && !taken.contains($0.event.index) }
                .map { (index: $0.event.index, gap: abs($0.slot.timeIntervalSince(slot.scheduledAt))) }
                .filter { $0.gap <= driftTolerance }
                .min { $0.gap < $1.gap }
            if let pick { taken.insert(pick.index) }
        }
        return taken.sorted()
    }

    /// Whether an occurrence of `medicationId` ringing at `start` is one of
    /// the resolved `slots`, by the same rule ``eventsToComplete`` uses. The
    /// critical alarms use it to suspend today's occurrence of a dose already
    /// taken (#188 (5)). `plannedSlot` is the slot the plan gave it.
    static func occurrenceIsResolved(
        medicationId: String,
        start: Date,
        plannedSlot: Date? = nil,
        slots: [ResolvedSlot],
        deviceTimeZone: TimeZone,
        accountTimeZone: TimeZone
    ) -> Bool {
        let clock = MedicationReminderClock(account: accountTimeZone, device: deviceTimeZone)
        let named = plannedSlot ?? clock.slot(ringing: start)
        return slots.contains { slot in
            slot.medicationId == medicationId && abs(named.timeIntervalSince(slot.scheduledAt)) <= driftTolerance
        }
    }
}

#if canImport(Spezi) && canImport(SpeziScheduler)
    extension MedicationReminderCompletion {
        /// Completes the reminder events of `slots` and re-plans the pending
        /// notifications. Silent no-op before Spezi has booted.
        @MainActor
        static func completeReminders(
            for slots: [ResolvedSlot],
            deviceTimeZone: TimeZone = .current,
            accountTimeZone: TimeZone
        ) {
            guard !slots.isEmpty,
                  let spezi = SpeziAppDelegate.spezi,
                  let scheduler = spezi.module(Scheduler.self),
                  let earliest = slots.map(\.scheduledAt).min(),
                  let latest = slots.map(\.scheduledAt).max() else { return }
            // Wide enough for any two zones (UTC-12 to UTC+14).
            let margin: TimeInterval = 27 * 60 * 60
            do {
                let events = try scheduler.queryEvents(for: earliest.addingTimeInterval(-margin) ..< latest.addingTimeInterval(margin))
                let open: [ReminderEvent] = events.enumerated().compactMap { index, event in
                    guard !event.isCompleted,
                          let medicationId = MedicationsSchedulerModule.medicationId(fromTaskID: event.task.id) else { return nil }
                    return ReminderEvent(
                        index: index, medicationId: medicationId, start: event.occurrence.start,
                        plannedSlot: MedicationsSchedulerModule.accountSlot(fromTags: event.task.tags)
                    )
                }
                let picks = eventsToComplete(
                    events: open,
                    slots: slots,
                    deviceTimeZone: deviceTimeZone,
                    accountTimeZone: accountTimeZone
                )
                guard !picks.isEmpty else { return }
                for index in picks {
                    _ = try? events[index].complete(ignoreCompletionPolicy: true)
                }
                scheduler.manuallyScheduleNotificationRefresh()
                // A count only — operator-grade, no PII.
                // swiftlint:disable:next hllog_public_privacy_interpolation
                HLLog.notifications.info("Reminder completion: \(picks.count, privacy: .public) reminder(s) silenced")
            } catch {
                HLLog.notifications.error(
                    "Reminder completion: queryEvents failed err=\(LogSanitizer.redact(String(describing: error)), privacy: .public)"
                )
            }
        }
    }
#endif
