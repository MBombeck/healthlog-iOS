import Foundation

extension AppContainer {
    /// **Drive the Home / Lock-Screen widgets from the
    /// store.**
    ///
    /// Chains onto `MedicationsStore.onIntakesDidChange` (composing with
    /// any pre-existing closure — badge refresh, Live-Activity reconcile —
    /// so all fire) and refreshes the App Group widget snapshot + reloads
    /// the widget timelines whenever the medication schedule / today's
    /// intakes change. The actual mapping is the pure
    /// ``WidgetSnapshot/make(medications:serverIntakes:now:calendar:)``; this
    /// method is the thin glue that reads the live store arrays and hands
    /// them to the ``WidgetSnapshotWriter``.
    ///
    /// **Idempotent + cheap:** the writer re-encodes a tiny JSON blob and
    /// asks WidgetKit to reload by kind. Both are safe to call after every
    /// store load — WidgetKit coalesces rapid reloads itself.
    static func wireWidgetSnapshot(
        writer: WidgetSnapshotWriter,
        medicationsStore: MedicationsStore
    ) {
        let previous = medicationsStore.onIntakesDidChange
        medicationsStore.onIntakesDidChange = { [weak medicationsStore] in
            previous?()
            // Without the list the snapshot would say "nothing due" for every
            // medication; the one on disk stays until the list is there.
            guard let medicationsStore, medicationsStore.hasListForChange() else { return }
            writer.refresh(
                medications: medicationsStore.dueMedications,
                derivedIntakes: medicationsStore.derivedTodayIntakes,
                resolvedElsewhere: medicationsStore.resolvedDosesOfOtherDays(),
                serverCompliancePercent: aggregateServerCompliancePercent(medicationsStore),
                timeZone: medicationsStore.profileTimeZone
            )
        }
    }

    /// **The account-level percentage the compliance widget's ring tracks —
    /// only when the server has one to give.**
    ///
    /// The server's canonical compliance lives PER medication
    /// (`complianceCardSnapshots`, from `GET /api/medications/compliance`).
    /// Until 1.0.3 this averaged the per-medication headline rates unweighted,
    /// so a weekly injection with one missed dose weighed as much as a
    /// twice-daily tablet with sixty doses — a number no server computes. The
    /// server publishes no account-level rate, so:
    ///
    /// - exactly ONE applicable medication with a server value → its rate
    ///   (that rate IS the account rate);
    /// - otherwise → `nil`, and the widget ring shows the literal today
    ///   count ("x of y doses") it already shows as its centre label.
    ///
    /// Not-applicable medications (`applicable: false`, NO_LOCAL_SCHEDULE)
    /// carry zero placeholders and never count. The server issue for an
    /// account-level rate is in the B2 report.
    ///
    /// #126 P2 (server v1.42.0) — the server now publishes that account rate
    /// (`meta.aggregate`, weighted by expected doses). Its 7-day figure wins
    /// whenever it was built from exactly the applicable medications the store
    /// shows; the single-medication rule above stays the fallback for an older
    /// server.
    static func aggregateServerCompliancePercent(
        _ store: MedicationsStore
    ) -> Int? {
        let activeIDs = Set(store.medications.filter(\.countsAsActive).map(\.id))
        return serverCompliancePercent(
            activeIDs: activeIDs,
            snapshots: store.complianceCardSnapshots,
            aggregate: MedicationComplianceAggregateMirror.shared.aggregate(
                matching: applicableIDs(activeIDs: activeIDs, snapshots: store.complianceCardSnapshots)
            )
        )
    }

    /// Pure core of ``aggregateServerCompliancePercent(_:)``.
    static func serverCompliancePercent(
        activeIDs: Set<String>,
        snapshots: [String: MedicationsStore.ComplianceCardSnapshot],
        aggregate: MedicationComplianceAggregate? = nil
    ) -> Int? {
        if let aggregate { return aggregate.compliance7.rate }
        let rates: [Int] = snapshots
            .filter { activeIDs.contains($0.key) && $0.value.applicable }
            .compactMap { $0.value.displayRows.first?.rate }
        guard rates.count == 1 else { return nil }
        return rates.first
    }

    /// The active medications the server calls applicable, by id.
    static func applicableIDs(
        activeIDs: Set<String>,
        snapshots: [String: MedicationsStore.ComplianceCardSnapshot]
    ) -> Set<String> {
        Set(snapshots.filter { activeIDs.contains($0.key) && $0.value.applicable }.keys)
    }

    /// Drive the interactive mood widget glance from
    /// the mood store. Chains onto `MoodStore.onEntriesDidChange` (composing
    /// with any pre-existing closure) and refreshes ONLY the mood field of the
    /// App Group snapshot (`refreshMood`) — the med refresh path owns dose +
    /// compliance. Maps the store's most-recent entry to the tiny
    /// `RecentMood` (score + timestamp only, no note/tags).
    static func wireMoodWidgetSnapshot(
        writer: WidgetSnapshotWriter,
        moodStore: MoodStore
    ) {
        let previous = moodStore.onEntriesDidChange
        moodStore.onEntriesDidChange = { [weak moodStore] in
            previous?()
            guard let moodStore else { return }
            // The widget answers "your latest mood" with ONE row,
            // and a newer entry whose level this build cannot name has no
            // number to put in that slot. It must not displace the person's
            // real latest reading, so the glance takes the latest NAMEABLE one
            // (``MoodEntry/latestNameable(_:)``, the same rule the watch obeys).
            //
            // Fix round 1 — over the WHOLE loaded window, not `recents(limit:
            // 20)`. That cap was a bare constant: a person whose twenty newest
            // entries all carried an unnameable level lost the glance entirely,
            // silently and for no stated reason. `entries` is already in memory
            // and the scan is linear over it.
            let recent = MoodEntry.latestNameable(moodStore.entries)
            writer.refreshMood(
                recentMood: recent.map {
                    WidgetSnapshot.RecentMood(score: $0.score, loggedAt: $0.entry.recordedAt)
                }
            )
        }
    }

    /// **v0.15 companion-#3** — drive the Personal Health Score ring widget from
    /// the dashboard score store. Chains onto `HealthScoreStore.onScoreDidChange`
    /// (composing with any pre-existing closure) and refreshes ONLY the score
    /// field of the App Group snapshot (`refreshHealthScore`). Mirrors the
    /// server score + band verbatim — never recomputes (server-first). A score
    /// off the disk keeps the time the server gave it, so yesterday's is never
    /// named today's (#379).
    static func wireHealthScoreWidgetSnapshot(
        writer: WidgetSnapshotWriter,
        healthScoreStore: HealthScoreStore
    ) {
        let previous = healthScoreStore.onScoreDidChange
        healthScoreStore.onScoreDidChange = { [weak healthScoreStore] score in
            previous?(score)
            // No known time is an old one, never today.
            let asOf = healthScoreStore?.scoreAsOf ?? .distantPast
            writer.refreshHealthScore(WidgetSnapshot.HealthScoreGlance.make(from: score, asOf: asOf))
        }
    }

    /// **v0.15 companion-#3** — drive the latest-measurement glance widget from
    /// the measurements store. Chains onto `MeasurementsStore.onRecentDidChange`
    /// (composing with any pre-existing closure) and refreshes ONLY the
    /// latest-measurement field of the App Group snapshot
    /// (`refreshLatestMeasurement`). The default metric is simply the most
    /// recent reading across all kinds (the newest `recordedAt`) — the
    /// glanceable "your last measurement", formatted exactly like the dashboard
    /// tile via the user's unit preferences.
    static func wireLatestMeasurementWidgetSnapshot(
        writer: WidgetSnapshotWriter,
        measurementsStore: MeasurementsStore,
        unitPreferences: @escaping @MainActor () -> UnitPreferences
    ) {
        let previous = measurementsStore.onRecentDidChange
        let lastPage = RecentPageMemory()
        measurementsStore.onRecentDidChange = { recent in
            previous?(recent)
            let deleted = WidgetSnapshot.MetricGlance.deletedKinds(previous: lastPage.rows, current: recent)
            lastPage.rows = recent
            // The newest NAMED reading: a row on the unknown
            // sentinel must never displace the person's real latest value in
            // the one slot the widget has for a number.
            let latest = Measurement.latestNamedReading(in: recent)
            let units = unitPreferences()
            writer.refreshLatestMeasurement(
                WidgetSnapshot.LatestMeasurement.make(from: latest, units: units),
                glances: WidgetSnapshot.MetricGlance.makeAll(from: recent, units: units),
                // The newest page holds at most `load(limit:)` rows; a full one may have cut kinds off.
                pageMayBeTruncated: recent.count >= 400,
                discardingKinds: deleted
            )
        }
    }

    /// Reconcile the iOS-local evening mood reminder on
    /// every mood entry change. Chains onto `MoodStore.onEntriesDidChange`
    /// (composing with the widget refresh wired above) so logging a mood while
    /// the app is open immediately cancels the pending reminder — it never
    /// double-fires with the server push. Reads the toggle + today-state
    /// lazily so a later settings change is honoured.
    static func wireMoodReminderReconcile(
        moodStore: MoodStore,
        notifications: NotificationService,
        settingsStore: SettingsStore
    ) {
        let previous = moodStore.onEntriesDidChange
        moodStore.onEntriesDidChange = { [weak moodStore, weak notifications, weak settingsStore] in
            previous?()
            guard moodStore != nil, let notifications, let settingsStore else { return }
            let enabled = settingsStore.profile?.moodReminderEnabled
            // Repeating trigger; the "logged today" suppression is a
            // foreground `willPresent` concern, not a re-arm input.
            Task {
                await notifications.reconcileMoodReminder(
                    enabled: enabled,
                    hour: MoodReminderPrefStore.hour()
                )
            }
        }
        // The toggle itself re-arms/cancels immediately. Until now
        // only the next foreground pass did, so "off" at 21:50 still fired at
        // 22:00 and "on" armed nothing until the app was reopened.
        settingsStore.onMoodReminderEnabledChanged = { [weak notifications] enabled in
            guard let notifications else { return }
            Task {
                await notifications.reconcileMoodReminder(
                    enabled: enabled,
                    hour: MoodReminderPrefStore.hour()
                )
            }
        }
    }

    /// Re-arm the iOS-local evening reminder the moment the user
    /// picks a new hour on the Notifications screen (the store is screen-owned,
    /// so it is wired at construction, not in the composition root).
    func wireMoodReminderHourChanges(on store: NotificationsStore) {
        store.onMoodReminderHourChanged = { [weak self] hour in
            guard let self else { return }
            let enabled = settingsStore.profile?.moodReminderEnabled
            Task {
                await self.notifications.reconcileMoodReminder(enabled: enabled, hour: hour)
            }
        }
    }
}

/// The newest page as the widget wiring saw it last, to tell a deleted reading
/// from one that only rolled off the end of the page.
@MainActor
final class RecentPageMemory {
    var rows: [Measurement] = []
    /// Kinds that lost a reading since they were last asked for (the watch).
    var deletedKinds: Set<String> = []
}
