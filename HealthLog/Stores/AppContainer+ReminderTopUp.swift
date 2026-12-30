import Foundation

extension AppContainer {
    /// **R5** — wire the cache-only reminder top-up into every background wake
    /// the app gets without being opened: both BGTasks, every silent push and
    /// every action on a medication reminder (the last two reach it through
    /// `NotificationService.backgroundSync`). The store is `@MainActor`, so the
    /// `@Sendable` hook hops there and awaits the reconcile inline, before the
    /// BGTask or the push completion is reported. The weak capture makes a
    /// torn-down container a no-op.
    ///
    /// **N3** — the top-up's critical-alarm pass runs as a task; the hook now
    /// waits until AlarmKit has it, so a wake that only tops up (a reminder
    /// action, a push without dose data) does not end with the alarm half set.
    static func wireReminderTopUpHook(
        backgroundSync: BackgroundSyncCoordinator,
        medicationsStore: MedicationsStore
    ) {
        backgroundSync.attachReminderTopUpHook(reminderTopUpHook(
            topUp: { [weak medicationsStore] in
                _ = await medicationsStore?.topUpRemindersFromCache()
            },
            settle: { await criticalAlarmReconcilesSettled() }
        ))
    }

    /// The hook: the top-up, then the wait for every alarm reconcile it started.
    nonisolated static func reminderTopUpHook(
        topUp: @escaping @Sendable () async -> Void,
        settle: @escaping @Sendable () async -> Void
    ) -> @Sendable () async -> Void {
        {
            await topUp()
            await settle()
        }
    }

    /// **M4** — every intake change tells the background coordinator when the
    /// next open dose is due, so the next app refresh can be asked for shortly
    /// before it (``BackgroundSyncCoordinator/refreshEarliestBegin(now:nextOpenSlot:)``).
    static func wireRefreshLeadIn(
        backgroundSync: BackgroundSyncCoordinator,
        medicationsStore: MedicationsStore
    ) {
        let previous = medicationsStore.onIntakesDidChange
        medicationsStore.onIntakesDidChange = { [weak medicationsStore] in
            previous?()
            guard let medicationsStore, medicationsStore.knowsDoses else { return }
            backgroundSync.noteNextOpenDose(MedicationsStore.nextOpenSlot(in: medicationsStore.derivedTodayIntakes, now: .now))
        }
    }
}

extension MedicationsStore {
    /// M4 — the next instant ahead of `now` at which an open dose of today is
    /// due: a pending row's slot, a snoozed row's snooze end. `nil` when none.
    nonisolated static func nextOpenSlot(in intakes: [MedicationIntake], now: Date) -> Date? {
        intakes.compactMap { intake -> Date? in
            switch intake.status {
            case .pending: intake.doseState?.slotInstant ?? intake.scheduledAt
            case .snoozed: intake.snoozedUntil ?? intake.doseState?.slotInstant ?? intake.scheduledAt
            case .taken, .skipped, .missed, .unknown: nil
            }
        }
        .filter { $0 > now }
        .min()
    }
}
