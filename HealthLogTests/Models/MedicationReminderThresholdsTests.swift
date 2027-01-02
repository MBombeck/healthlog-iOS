#if !SWIFT_PACKAGE
    import Foundation
    @testable import HealthLog
    import Synchronization
    import Testing

    /// **#303 — the operator's late / missed thresholds.**
    ///
    /// The card, the Live Activity and the widget grade an overdue dose with the
    /// deployment's `lateMinutes` / `missedMinutes` from
    /// `GET /api/settings/reminder-thresholds`; without an answer they keep the
    /// web defaults 120 / 240.
    @Suite("Medication reminder thresholds (#303)")
    struct MedicationReminderThresholdsTests {
        private let tz = TimeZone(identifier: "Europe/Berlin") ?? .gmt

        private func berlin(hour: Int, minute: Int) -> Date {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = tz
            let components = DateComponents(year: 2026, month: 5, day: 20, hour: hour, minute: minute)
            return calendar.date(from: components) ?? .distantPast
        }

        /// Daily medication with a `[19:00, 20:00]` window, not taken today.
        private var medication: Medication {
            let start = TimeOfDay(hour: 19, minute: 0)
            let entry = ScheduleEntry(
                cadence: .daily,
                timesOfDay: [start],
                windowStart: start,
                windowEnd: TimeOfDay(hour: 20, minute: 0)
            )
            return Medication(
                id: "med-303",
                name: "Lisinopril",
                dose: "5 mg",
                schedule: MedicationSchedule(entries: [entry]),
                lastTakenAt: nil,
                todayEventCount: 0,
                active: true
            )
        }

        private func suite() throws -> (name: String, defaults: UserDefaults) {
            let name = "test-303-\(UUID().uuidString)"
            return try (name, #require(UserDefaults(suiteName: name)))
        }

        private func status(at hour: Int, _ minute: Int, _ thresholds: MedicationReminderThresholds) -> MedicationWindowStatus? {
            MedicationWindowStatus.reduce(
                medication: medication,
                now: berlin(hour: hour, minute: minute),
                timeZone: tz,
                thresholds: thresholds
            )
        }

        // MARK: - Grading

        @Test("custom thresholds move the late and very late boundaries")
        func customThresholdsMoveBoundaries() {
            let custom = MedicationReminderThresholds(lateMinutes: 30, missedMinutes: 90)
            #expect(status(at: 20, 20, custom) == .late, "20 min past the end is inside 30")
            #expect(status(at: 21, 0, custom) == .veryLate, "60 min past is beyond late, inside missed")
            #expect(status(at: 21, 40, custom) == nil, "100 min past is beyond missed")
            // The same instants under the defaults.
            #expect(status(at: 21, 0, .standard) == .late)
            #expect(status(at: 21, 40, .standard) == .late)
            #expect(status(at: 22, 30, .standard) == .veryLate)
        }

        @Test("the stored pair is what the grading reads")
        func storedPairIsGraded() throws {
            let (_, defaults) = try suite()
            MedicationReminderThresholds.record(lateMinutes: 30, missedMinutes: 90, defaults: defaults)
            let stored = MedicationReminderThresholds.current(defaults: defaults)
            #expect(stored == MedicationReminderThresholds(lateMinutes: 30, missedMinutes: 90))
            #expect(status(at: 21, 0, stored) == .veryLate)
        }

        // MARK: - Fallback

        @Test("nothing stored reads the web defaults")
        func nothingStoredIsStandard() throws {
            let (_, defaults) = try suite()
            #expect(MedicationReminderThresholds.current(defaults: defaults) == .standard)
            #expect(MedicationReminderThresholds.current(defaults: nil) == .standard)
            #expect(MedicationWindowStatus.defaultLateMinutes == 120)
            #expect(MedicationWindowStatus.defaultMissedMinutes == 240)
        }

        @Test("a missing or broken field falls back on its own side", arguments: [
            (nil as Int?, 90 as Int?, 120, 90),
            (30, nil, 30, 240),
            (0, 90, 120, 90),
            (30, 5000, 30, 240)
        ])
        func brokenFieldFallsBack(late: Int?, missed: Int?, expectedLate: Int, expectedMissed: Int) throws {
            let (_, defaults) = try suite()
            MedicationReminderThresholds.record(lateMinutes: 45, missedMinutes: 100, defaults: defaults)
            MedicationReminderThresholds.record(lateMinutes: late, missedMinutes: missed, defaults: defaults)
            let current = MedicationReminderThresholds.current(defaults: defaults)
            #expect(current == MedicationReminderThresholds(lateMinutes: expectedLate, missedMinutes: expectedMissed))
        }

        @Test("a server change forgets the previous host's pair")
        func forgetRestoresStandard() throws {
            let (_, defaults) = try suite()
            MedicationReminderThresholds.record(lateMinutes: 30, missedMinutes: 90, defaults: defaults)
            MedicationReminderThresholds.forget(defaults: defaults)
            #expect(MedicationReminderThresholds.current(defaults: defaults) == .standard)
        }

        // MARK: - Read

        @Test("the read stores the answer and asks once per window")
        func readStoresAndThrottles() async throws {
            let (name, defaults) = try suite()
            let body = #"{"lateMinutes":30,"missedMinutes":90,"lowStockRunwayDays":7,"reorderLeadDays":null}"#
            let api = ThresholdsAPI(answer: .success(body))
            let repo = try MedicationsRepository(api: api, outbox: OutboxQueue(inMemory: true))
            await repo.useCapabilitySuite(name)
            let now = Date(timeIntervalSince1970: 1_800_000_000)

            await repo.refreshReminderThresholds(now: now)
            let stored = MedicationReminderThresholds.current(defaults: defaults)
            #expect(stored == MedicationReminderThresholds(lateMinutes: 30, missedMinutes: 90))
            await repo.refreshReminderThresholds(now: now.addingTimeInterval(60))
            #expect(api.paths == ["/api/settings/reminder-thresholds"], "a return inside the window does not ask again")
            let later = now.addingTimeInterval(MedicationsRepository.reminderThresholdsFreshFor + 1)
            await repo.refreshReminderThresholds(now: later)
            #expect(api.paths.count == 2)
        }

        @Test("a failed read keeps the defaults")
        func failedReadKeepsDefaults() async throws {
            let (name, defaults) = try suite()
            let api = ThresholdsAPI(answer: .failure(.offline))
            let repo = try MedicationsRepository(api: api, outbox: OutboxQueue(inMemory: true))
            await repo.useCapabilitySuite(name)
            await repo.refreshReminderThresholds()
            #expect(api.paths.count == 1)
            #expect(MedicationReminderThresholds.current(defaults: defaults) == .standard)
        }
    }

    /// Answers every request with one scripted JSON body or error.
    private final class ThresholdsAPI: APIClientProtocol, @unchecked Sendable {
        private let answer: Result<String, HLError>
        private let recorded = Mutex<[String]>([])

        init(answer: Result<String, HLError>) {
            self.answer = answer
        }

        var paths: [String] {
            recorded.withLock { $0 }
        }

        func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
            recorded.withLock { $0.append(request.path) }
            let json = try answer.get()
            return try JSONDecoder.hlDefault.decode(T.self, from: Data(json.utf8))
        }

        func sendVoid(_ request: APIRequest<EmptyPayload>) async throws {
            _ = try await send(request)
        }

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.unknown("not stubbed")
        }
    }
#endif
