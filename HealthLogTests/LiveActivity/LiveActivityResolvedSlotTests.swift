#if canImport(ActivityKit)
    import ActivityKit
    import Foundation
    @testable import HealthLog
    import Testing

    // 1.7 — Alex: "Beim Öffnen und auf dem Sperrbildschirm darf nie eine Dosis
    // als fällig/überfällig erscheinen, die schon genommen ist." Device test of
    // build 319: B (18:00) taken on the web at 18:07, A due at 20:00. The fresh
    // today answer said B taken, the plan surfaced A, and B's Activity counted
    // on as overdue, because only the surfaced medication's Activities were
    // ever ended.

    @MainActor
    @Suite("1.7 — a resolved slot never stays on the Lock Screen")
    struct LiveActivityResolvedSlotTests {
        /// Keeps the running Activities by medication, the way ActivityKit
        /// would after each call.
        @MainActor
        private final class RunningSpy: MedicationLiveActivityReconciling {
            var areActivitiesEnabled = true
            private(set) var running: [String: Date] = [:]
            private(set) var log: [String] = []

            init(running: [String: Date]) {
                self.running = running
            }

            func start(
                medicationId: String,
                medicationName _: String,
                doseText _: String,
                scheduledFireDate: Date,
                isOverdue _: Bool,
                now _: Date
            ) async -> String? {
                log.append("start \(medicationId)")
                running[medicationId] = scheduledFireDate
                return medicationId
            }

            func end(
                medicationId: String,
                finalStatus _: MedicationActivityAttributes.ContentState.Status,
                countdownTarget _: Date,
                dismissalPolicy _: ActivityUIDismissalPolicy
            ) async {
                log.append("end \(medicationId)")
                running[medicationId] = nil
            }

            func endAll(dismissalPolicy _: ActivityUIDismissalPolicy) async {
                log.append("endAll")
                running = [:]
            }

            func endAll(except medicationId: String, dismissalPolicy _: ActivityUIDismissalPolicy) async {
                log.append("endAll except \(medicationId)")
                running = running.filter { $0.key == medicationId }
            }
        }

        private static let berlin = TimeZone(identifier: "Europe/Berlin") ?? .current
        private static let calendar = MedicationLiveActivityPlan.calendar(in: berlin)

        private static func at(_ hour: Int, _ minute: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 11, day: 22, hour: hour, minute: minute)) ?? .distantPast
        }

        private static func medication(_ id: String, _ hour: Int) -> Medication {
            Medication(
                id: id,
                name: "Test Medication \(id)",
                dose: "1",
                schedule: MedicationSchedule(times: [TimeOfDay(hour: hour, minute: 0)]),
                notificationsEnabled: true,
                active: true
            )
        }

        private static func takenOnTheWeb(_ id: String, slot: Date, at takenAt: Date) -> MedicationIntake {
            MedicationIntake(
                id: "intake-\(id)", medicationId: id, scheduledAt: slot, takenAt: takenAt, status: .taken,
                takenVia: "WEB", doseState: ServerDoseState(state: "taken", dueAt: slot, slotInstant: slot)
            )
        }

        @Test("B taken on the web while A is the next dose: B's Activity ends, A's starts")
        func takenDoseOfAnotherMedicationEnds() async {
            let slotB = Self.at(18, 0)
            let spy = RunningSpy(running: ["B": slotB])
            await AppContainer.reconcileMedicationLiveActivityAwaiting(
                controller: spy,
                medications: [Self.medication("A", 20), Self.medication("B", 18)],
                intakes: [Self.takenOnTheWeb("B", slot: slotB, at: Self.at(18, 7))],
                now: Self.at(18, 12),
                timeZone: Self.berlin
            )
            #expect(spy.running["B"] == nil, "a dose taken elsewhere never keeps its Activity")
            #expect(spy.running["A"] == Self.at(20, 0))
            #expect(spy.log == ["endAll except A", "start A"])
        }

        @Test("the fire-and-forget reconcile of a store change ends it too")
        func storeCallbackPathEnds() async {
            let slotB = Self.at(18, 0)
            let spy = RunningSpy(running: ["B": slotB])
            AppContainer.reconcileMedicationLiveActivity(
                controller: spy,
                medications: [Self.medication("A", 20), Self.medication("B", 18)],
                intakes: [Self.takenOnTheWeb("B", slot: slotB, at: Self.at(18, 7))],
                now: Self.at(18, 12),
                timeZone: Self.berlin
            )
            for _ in 0 ..< 200 where spy.running["B"] != nil {
                try? await Task.sleep(for: .milliseconds(5))
            }
            #expect(spy.running["B"] == nil)
        }

        @Test("the extension's ledger resolves B before the store has the server's answer")
        func ledgerResolvesBeforeTheReload() async throws {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("la-ledger-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: url) }
            let outbox = try OutboxQueue(inMemory: true)
            let store = MedicationsStore(repo: MedicationsRepository(api: NoAPI(), outbox: outbox), swr: nil)
            store.resolvedDoseLedger = ResolvedDoseLedger(url: url)
            let slotB = Self.at(18, 0)
            store._testForceSet(todayIntakes: [MedicationIntake(
                id: "intake-B", medicationId: "B", scheduledAt: slotB, status: .pending,
                doseState: ServerDoseState(state: "due", dueAt: slotB, slotInstant: slotB)
            )])
            // The confirmation push wrote the take into the App Group; no reload yet.
            store.resolvedDoseLedger.record(ResolvedDose(
                medicationId: "B", slotAt: slotB, takenAt: Self.at(18, 7), recordedAt: .now, outcome: .taken
            ))
            let intakes = store.liveActivityIntakes()
            #expect(MedicationLiveActivityPlan.isResolved(
                medicationId: "B", scheduledFor: slotB, intakes: intakes, calendar: Self.calendar
            ))
            let spy = RunningSpy(running: ["B": slotB])
            await AppContainer.reconcileMedicationLiveActivityAwaiting(
                controller: spy,
                medications: [Self.medication("A", 20), Self.medication("B", 18)],
                intakes: intakes,
                now: Self.at(18, 8),
                timeZone: Self.berlin
            )
            #expect(spy.running["B"] == nil, "the stale row must not update B as due")
            #expect(!spy.log.contains("start B"))
        }

        @Test("an open dose of the same medication keeps its Activity")
        func openDoseStays() async {
            let slotB = Self.at(18, 0)
            let spy = RunningSpy(running: ["B": slotB])
            await AppContainer.reconcileMedicationLiveActivityAwaiting(
                controller: spy,
                medications: [Self.medication("A", 20), Self.medication("B", 18)],
                intakes: [],
                now: Self.at(18, 12),
                timeZone: Self.berlin
            )
            #expect(spy.running.keys.sorted() == ["B"], "the sooner open dose owns the Activity")
        }

        private final class NoAPI: APIClientProtocol, @unchecked Sendable {
            func send<T: Decodable & Sendable>(_: APIRequest<T>) async throws -> T {
                throw HLError.unknown("not stubbed")
            }

            func sendVoid(_: APIRequest<EmptyPayload>) async throws {
                throw HLError.unknown("not stubbed")
            }

            func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
                throw HLError.unknown("not stubbed")
            }
        }
    }
#endif
