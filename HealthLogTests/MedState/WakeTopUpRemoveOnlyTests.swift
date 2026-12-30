#if canImport(ActivityKit)
    import ActivityKit
    import Foundation
    @testable import HealthLog
    import Testing

    // swiftlint:disable force_unwrapping

    /// **1.7 — an unconfirmed dose state may only remove.**
    ///
    /// The reminder top-up runs on every background wake. In a process the
    /// wake just launched the store held no today rows, so the Live Activity
    /// reconcile started or confirmed a dose taken elsewhere, and the planners
    /// knew no resolved slot. These cases pin the wake's rule: the row on disk
    /// and the extension's ledger come in first, and without a confirmed state
    /// nothing starts; what is resolved ends. An open dose keeps its reminder.
    @Suite("1.7 — a wake's top-up only removes without a confirmed dose state", .serialized, .mockURLSession)
    @MainActor
    struct WakeTopUpRemoveOnlyTests {
        private enum Event: Equatable { case start(String), end(String), endAll, endAllExcept(String) }

        @MainActor
        private final class Spy: MedicationLiveActivityReconciling {
            var areActivitiesEnabled = true
            private(set) var events: [Event] = []

            @discardableResult
            func start(
                medicationId: String,
                medicationName _: String,
                doseText _: String,
                scheduledFireDate _: Date,
                isOverdue _: Bool,
                now _: Date
            ) async -> String? {
                events.append(.start(medicationId))
                return medicationId
            }

            func end(
                medicationId: String,
                finalStatus _: MedicationActivityAttributes.ContentState.Status,
                countdownTarget _: Date,
                dismissalPolicy _: ActivityUIDismissalPolicy
            ) async {
                events.append(.end(medicationId))
            }

            func endAll(dismissalPolicy _: ActivityUIDismissalPolicy) async {
                events.append(.endAll)
            }

            func endAll(except medicationId: String, dismissalPolicy _: ActivityUIDismissalPolicy) async {
                events.append(.endAllExcept(medicationId))
            }
        }

        private final class StubReach: ReachabilityProviding, @unchecked Sendable {
            var isOnlineStream: AsyncStream<Bool> {
                get async { AsyncStream { continuation in
                    continuation.yield(true)
                    continuation.finish()
                } }
            }

            func isCurrentlyOnline() async -> Bool {
                true
            }
        }

        private final class RequestCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            func hit() {
                lock.withLock { count += 1 }
            }

            var value: Int {
                lock.withLock { count }
            }
        }

        /// One wake: a clock, the slot due this very minute, and a store the
        /// wake just launched (medications on disk only).
        private struct Wake {
            let now: Date
            let slot: Date
            let store: MedicationsStore
            let cache: SWRCache
            let counter: RequestCounter

            var todayKey: CacheKey {
                .medicationsTodayIntakes(day: MedicationDayKey.string(timeZone: .current))
            }

            func intake(_ medicationId: String, _ status: IntakeStatus) -> MedicationIntake {
                MedicationIntake(
                    id: "intake-\(medicationId)",
                    medicationId: medicationId,
                    scheduledAt: slot,
                    takenAt: status == .taken ? now : nil,
                    status: status
                )
            }
        }

        private func makeWake() async throws -> Wake {
            let now = Date.now
            let calendar = Calendar.current
            let time = calendar.dateComponents([.hour, .minute], from: now)
            let slot = try #require(calendar.date(bySettingHour: time.hour!, minute: time.minute!, second: 0, of: now))
            let medications = ["med-a", "med-b"].map { id in
                Medication(
                    id: id,
                    name: "Medication \(id)",
                    dose: "1",
                    schedule: MedicationSchedule(times: [TimeOfDay(hour: time.hour!, minute: time.minute!)]),
                    notificationsEnabled: true,
                    active: true
                )
            }
            let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
            try await cache.write(.medicationsList, payload: JSONEncoder.hlDefault.encode(medications))
            let counter = RequestCounter()
            MockURLProtocol.install { req in
                counter.hit()
                return (HTTPURLResponse(url: req.url!, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: nil)!, Data())
            }
            let keychain = InMemoryKeychain()
            try? keychain.setString("token", forKey: KeychainKey.authToken)
            let env = AppEnvironment(
                baseURL: URL(string: "https://test.healthlog.local")!,
                bundleID: "dev.healthlog.app",
                appVersion: "1.7.0",
                buildNumber: "1"
            )
            let api = APIClient(environment: env, keychain: keychain, sessionConfiguration: .mock())
            let repo = try MedicationsRepository(api: api, outbox: OutboxQueue(inMemory: true))
            let store = MedicationsStore(repo: repo, swr: SWRCoordinator(cache: cache, reachability: StubReach()))
            store.resolvedDoseLedger = ResolvedDoseLedger(url: FileManager.default.temporaryDirectory
                .appendingPathComponent("wake-ledger-\(UUID().uuidString).json"))
            return Wake(now: now, slot: slot, store: store, cache: cache, counter: counter)
        }

        /// Runs the top-up and reports whether its reconcile was remove-only.
        private func topUp(_ store: MedicationsStore) async -> (removesOnly: Bool?, planned: [String]) {
            var removesOnly: Bool?
            var planned: [String] = []
            store.onMedicationsDidChange = { [weak store] medications in
                removesOnly = store?.wakeReconcileRemovesOnly
                planned = medications.map(\.id)
            }
            #expect(await store.topUpRemindersFromCache())
            return (removesOnly, planned)
        }

        private func reconcile(_ wake: Wake, _ spy: Spy) async {
            await AppContainer.reconcileMedicationLiveActivityForWake(
                controller: spy,
                medicationsStore: wake.store,
                now: wake.now,
                isLiveActivityEnabled: { _ in true }
            )
        }

        @Test("cold process, ledger names a resolved slot: nothing starts, its Activity ends")
        func coldWakeWithLedgerOnlyRemoves() async throws {
            let wake = try await makeWake()
            wake.store.resolvedDoseLedger.record(ResolvedDose(medicationId: "med-a", slotAt: wake.slot, source: "WEB"))

            let result = await topUp(wake.store)
            #expect(result.removesOnly == true)
            #expect(wake.store.wakeReconcileRemovesOnly == false)

            let spy = Spy()
            await reconcile(wake, spy)
            #expect(spy.events == [.end("med-a")])
            #expect(wake.counter.value == 0)
        }

        @Test("cold process without any knowledge: the open dose starts no Activity")
        func coldWakeWithoutKnowledgeStartsNothing() async throws {
            let wake = try await makeWake()

            let result = await topUp(wake.store)
            #expect(result.removesOnly == true)

            let spy = Spy()
            await reconcile(wake, spy)
            #expect(spy.events.isEmpty)
        }

        @Test("cold process, old row on disk: it is loaded, the taken dose ends, the open one is not confirmed")
        func staleCachedRowsOnlyRemove() async throws {
            let wake = try await makeWake()
            try await wake.cache.write(
                wake.todayKey,
                payload: JSONEncoder.hlDefault.encode([wake.intake("med-a", .taken), wake.intake("med-b", .pending)]),
                at: wake.now.addingTimeInterval(-3600)
            )

            let result = await topUp(wake.store)
            #expect(result.removesOnly == true)
            #expect(wake.store.todayIntakes.map(\.id) == ["intake-med-a", "intake-med-b"])
            #expect(wake.store.plannerResolvedSlots.map(\.medicationId) == ["med-a"])

            let spy = Spy()
            await reconcile(wake, spy)
            #expect(spy.events == [.end("med-a")])
        }

        @Test("an open dose keeps its reminder: today's open slot and tomorrow's stay planned")
        func openDosesStayPlanned() async throws {
            let wake = try await makeWake()
            wake.store.resolvedDoseLedger.record(ResolvedDose(medicationId: "med-a", slotAt: wake.slot, source: "WEB"))

            let result = await topUp(wake.store)
            // Both medications still reach the planners.
            #expect(result.planned == ["med-a", "med-b"])

            let slots = wake.store.plannerResolvedSlots
            #expect(slots == [.init(medicationId: "med-a", scheduledAt: wake.slot)])
            let tomorrow = wake.slot.addingTimeInterval(24 * 60 * 60)
            func isResolved(_ medicationId: String, _ start: Date) -> Bool {
                MedicationReminderCompletion.occurrenceIsResolved(
                    medicationId: medicationId,
                    start: start,
                    slots: slots,
                    deviceTimeZone: .current,
                    accountTimeZone: .current
                )
            }
            #expect(isResolved("med-a", wake.slot))
            #expect(!isResolved("med-a", tomorrow))
            #expect(!isResolved("med-b", wake.slot))
            #expect(!isResolved("med-b", tomorrow))
        }

        // MARK: - M1: other days' resolved slots outlive the process

        /// A ledger on a defaults suite of its own.
        private struct StoredSlots {
            let suite = "wake-beyond-today-\(UUID().uuidString)"
            var ledger: ResolvedBeyondTodayLedger {
                ResolvedBeyondTodayLedger(defaults: UserDefaults(suiteName: suite)!)
            }

            func remove() {
                UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            }
        }

        private func alarms(_ medicationId: String, _ wake: Wake) throws -> [CriticalMedAlarmRouting.PlannedAlarm] {
            let medication = try #require(wake.store.medications.first { $0.id == medicationId })
            return CriticalMedAlarmRouting.plannedAlarms(
                for: medication, now: wake.now, timeZone: .current,
                resolvedSlots: wake.store.plannerResolvedSlots, deviceTimeZone: .current
            )
        }

        @Test("M1: a cold wake counts tomorrow's slot the last process knew as taken; open doses keep alarm and reminder")
        func coldWakeCountsStoredSlotOfAnotherDay() async throws {
            let wake = try await makeWake()
            let slots = StoredSlots()
            defer { slots.remove() }
            let stored = slots.ledger
            let calendar = Calendar.current
            let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: wake.slot))
            // Taken today, bound by the server to tomorrow's slot; the process ended.
            stored.write([.init(medicationId: "med-a", scheduledAt: tomorrow)])
            wake.store.beyondTodayLedger = stored

            let result = await topUp(wake.store)
            #expect(result.removesOnly == true, "no today rows, no answer: the wake is unconfirmed")
            #expect(result.planned == ["med-a", "med-b"])
            #expect(wake.store.plannerResolvedSlots.contains(.init(medicationId: "med-a", scheduledAt: tomorrow)))

            // The alarm leaves tomorrow out and keeps the week after.
            let weekday = try #require(Weekday(rawValue: calendar.component(.weekday, from: tomorrow) - 1))
            let medA = try alarms("med-a", wake)
            let weekAfter = try #require(calendar.date(byAdding: .day, value: 7, to: tomorrow))
            #expect(medA.contains(.fixed(at: weekAfter, slot: weekAfter)))
            #expect(!medA.contains { plan in
                guard case let .weekly(slot) = plan else { return false }
                return slot.weekdays.isEmpty || slot.weekdays.contains(weekday)
            })
            // The reminder planner reads the same slots.
            #expect(MedicationReminderCompletion.occurrenceIsResolved(
                medicationId: "med-a", start: tomorrow, slots: wake.store.plannerResolvedSlots,
                deviceTimeZone: .current, accountTimeZone: .current
            ))

            // Counter-check: the open dose keeps its alarm and its reminder.
            let time = calendar.dateComponents([.hour, .minute], from: wake.slot)
            #expect(try alarms("med-b", wake) == [.weekly(.init(
                hour: #require(time.hour),
                minute: #require(time.minute),
                weekdays: []
            ))])
            #expect(!MedicationReminderCompletion.occurrenceIsResolved(
                medicationId: "med-b", start: tomorrow, slots: wake.store.plannerResolvedSlots,
                deviceTimeZone: .current, accountTimeZone: .current
            ))
        }

        @Test("M1: every change is written for the next process; old slots and logout clear it")
        func storedSlotsAreWrittenAndCleared() async throws {
            let wake = try await makeWake()
            let slots = StoredSlots()
            defer { slots.remove() }
            let stored = slots.ledger
            wake.store.beyondTodayLedger = stored
            let tomorrow = wake.slot.addingTimeInterval(24 * 60 * 60)

            wake.store.noteResolvedSlot(medicationId: "med-a", slotAt: tomorrow)
            #expect(stored.read(now: wake.now) == [.init(medicationId: "med-a", scheduledAt: tomorrow)])
            // Past the window's look-back a slot is dropped on read.
            #expect(stored.read(now: tomorrow.addingTimeInterval(MedicationsStore.resolvedWindowLookBack + 60)).isEmpty)

            wake.store.clearOnLogout()
            #expect(stored.read(now: wake.now).isEmpty, "the next account adopts nothing")
        }

        @Test("M1 update path: a slot this process read anew wins over the stored one")
        func freshReadWinsOverStored() async throws {
            let wake = try await makeWake()
            let slots = StoredSlots()
            defer { slots.remove() }
            let stored = slots.ledger
            let tomorrow = wake.slot.addingTimeInterval(24 * 60 * 60)
            stored.write([.init(medicationId: "med-a", scheduledAt: tomorrow)])
            wake.store.beyondTodayLedger = stored
            // This process read med-a's window: the dose was undone on the web.
            wake.store.beyondToday.readAt["med-a"] = wake.now

            _ = await topUp(wake.store)
            #expect(!wake.store.plannerResolvedSlots.contains(.init(medicationId: "med-a", scheduledAt: tomorrow)))
        }

        @Test("confirmed state: today's open dose is reconciled as before")
        func confirmedStateReconcilesInFull() async throws {
            let wake = try await makeWake()
            try await wake.cache.write(
                wake.todayKey,
                payload: JSONEncoder.hlDefault.encode([wake.intake("med-a", .pending)]),
                at: wake.now
            )

            let result = await topUp(wake.store)
            #expect(result.removesOnly == false)
            #expect(wake.store.isDoseStateConfirmed(now: wake.now))

            let spy = Spy()
            await reconcile(wake, spy)
            #expect(spy.events.contains { if case .start = $0 { true } else { false } })
            #expect(!spy.events.contains { if case .end = $0 { true } else { false } })
            #expect(!spy.events.contains(.endAll))
        }
    }

    // swiftlint:enable force_unwrapping
#endif
