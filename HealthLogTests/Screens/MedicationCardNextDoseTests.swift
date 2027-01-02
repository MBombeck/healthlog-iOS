import Foundation
@testable import HealthLog
import Testing

/// The card never names a dose that is taken or skipped as the next one.
@Suite("MedicationCard: a settled dose is not the next one")
struct MedicationCardNextDoseTests {
    private static let berlin = TimeZone(identifier: "Europe/Berlin") ?? .gmt

    /// December 2026 on Berlin's clock.
    private static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = berlin
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)) ?? .distantPast
    }

    private static func medication(
        _ times: [(Int, Int)] = [(20, 0)], cadence: Cadence = .daily, nextDueAt: Date? = nil, overdue: Bool = false,
        lastTakenAt: Date? = nil
    ) -> Medication {
        let clock = times.map { TimeOfDay(hour: $0.0, minute: $0.1) }
        return Medication(
            id: "m1", name: "Lisinopril", dose: "5 mg",
            schedule: MedicationSchedule(entries: [ScheduleEntry(
                cadence: cadence, timesOfDay: clock, windowStart: clock.first ?? TimeOfDay(hour: 8, minute: 0)
            )]),
            lastTakenAt: lastTakenAt, createdAt: at(1, 0), nextDueAt: nextDueAt, nextDueOverdue: overdue
        )
    }

    private static func next(
        _ medication: Medication, settled: [Date] = [], open: [Date] = [], taken: Date? = nil, now: Date
    ) -> Date? {
        MedicationCard.computeNextDose(
            medication: medication, settledSlots: settled, openSlots: open, lastTakenAt: taken, timeZone: berlin, now: now
        )
    }

    @Test("20:00 taken at 19:20: tomorrow, with the server's new date, its old one and none", arguments: [
        Self.at(26, 20), Self.at(25, 20), nil
    ])
    func takenEarly(nextDueAt: Date?) {
        let now = Self.at(25, 19, 20)
        #expect(Self.next(Self.medication(nextDueAt: nextDueAt), settled: [Self.at(25, 20)], taken: now, now: now) == Self.at(26, 20))
    }

    @Test("nothing settled: the server's date, overdue too, else the plan")
    func unchanged() {
        let now = Self.at(25, 19)
        #expect(Self.next(Self.medication(nextDueAt: Self.at(25, 20)), now: now) == Self.at(25, 20))
        #expect(Self.next(Self.medication(), now: now) == Self.at(25, 20))
        #expect(Self.next(Self.medication(), now: Self.at(25, 21)) == Self.at(26, 20))
        #expect(Self.next(Self.medication(nextDueAt: Self.at(26, 20)), now: now) == Self.at(26, 20))
        let late = Self.medication(nextDueAt: Self.at(25, 20), overdue: true)
        #expect(Self.next(late, now: Self.at(25, 21)) == Self.at(25, 20))
        // Behind without the flag: the plan goes on, as before.
        #expect(Self.next(Self.medication(nextDueAt: Self.at(25, 20)), now: Self.at(25, 21)) == Self.at(26, 20))
    }

    @Test("overdue by an old answer, taken since")
    func overdue() {
        let late = Self.medication(nextDueAt: Self.at(25, 20), overdue: true)
        let now = Self.at(25, 20, 40)
        #expect(Self.next(late, settled: [Self.at(25, 20)], taken: now, now: now) == Self.at(26, 20))
    }

    @Test("several a day, two of them four minutes apart, and an extra dose at 19:57")
    func severalADay() {
        let now = Self.at(25, 13, 30)
        let three = Self.medication([(8, 0), (14, 0), (20, 0)], nextDueAt: Self.at(25, 14))
        #expect(Self.next(three, settled: [Self.at(25, 14)], taken: now, now: now) == Self.at(25, 20))
        #expect(Self.next(three, settled: [Self.at(25, 14), Self.at(25, 20)], taken: now, now: now) == Self.at(26, 8))
        #expect(Self.next(three, settled: [Self.at(25, 8)], now: now) == Self.at(25, 14))
        let close = Self.medication([(20, 0), (20, 4)], nextDueAt: Self.at(25, 20))
        #expect(Self.next(close, settled: [Self.at(25, 20)], now: now) == Self.at(25, 20, 4))
        let single = Self.medication(nextDueAt: Self.at(25, 20))
        #expect(Self.next(single, settled: [Self.at(25, 19, 57)], now: Self.at(25, 19, 58)) == Self.at(25, 20))
    }

    @Test("taken back: the slot is next again, also under a list that had moved on")
    func undone() {
        let now = Self.at(25, 19, 25)
        #expect(Self.next(Self.medication(nextDueAt: Self.at(25, 20)), open: [Self.at(25, 20)], now: now) == Self.at(25, 20))
        let moved = Self.medication(nextDueAt: Self.at(26, 20))
        #expect(Self.next(moved, open: [Self.at(25, 20)], now: now) == Self.at(25, 20))
        #expect(Self.next(moved, settled: [Self.at(25, 20)], open: [Self.at(25, 20)], now: now) == Self.at(26, 20))
    }

    @Test("weekly, taken a day early")
    func weekly() {
        // 27 December 2026 is a Sunday.
        let list = Self.medication([(9, 0)], cadence: .weekdays([.sun]), nextDueAt: Self.at(27, 9))
        let now = Self.at(26, 18)
        #expect(Self.next(list, now: now) == Self.at(27, 9))
        #expect(Self.next(list, settled: [Self.at(27, 9)], taken: now, now: now) == Self.at(34, 9))
    }

    @Test("every seven days: on from the take, after a skip from the slot")
    func rolling() {
        let list = Self.medication(
            [(9, 0)], cadence: .rolling(intervalDays: 7), nextDueAt: Self.at(21, 9), lastTakenAt: Self.at(13, 9)
        )
        let now = Self.at(18, 18)
        #expect(Self.next(list, taken: Self.at(13, 9), now: now) == Self.at(21, 9))
        #expect(Self.next(list, settled: [Self.at(21, 9)], taken: now, now: now) == Self.at(25, 9))
        #expect(Self.next(list, settled: [Self.at(21, 9)], taken: Self.at(13, 9), now: now) == Self.at(28, 9))
    }

    @Test("the open slots of the card are the server's own open rows")
    func openRows() {
        let slot = Self.at(25, 20)
        let rows = [
            MedicationIntake(id: "a", medicationId: "m1", scheduledAt: slot, status: .pending),
            MedicationIntake(id: "b", medicationId: "m1", scheduledAt: Self.at(25, 8), takenAt: slot, status: .taken),
            MedicationIntake(id: "c", medicationId: "m2", scheduledAt: Self.at(25, 9), status: .pending),
            MedicationIntake(
                id: MedicationIntake.synthesizedPlaceholderID(medicationId: "m1", scheduledAt: Self.at(25, 14)),
                medicationId: "m1", scheduledAt: Self.at(25, 14), status: .pending
            )
        ]
        #expect(ActiveMedicationsSection.openSlots(medicationId: "m1", todayIntakes: rows) == [slot])
    }
}

/// The same against the store, with the server out of reach.
@MainActor
@Suite("MedicationCard: a take in the queue moves the next dose on")
struct MedicationCardQueuedDoseTests {
    private final class OfflineAPI: APIClientProtocol, @unchecked Sendable {
        func send<T: Decodable & Sendable>(_: APIRequest<T>) async throws -> T {
            throw HLError.offline
        }

        func sendVoid(_: APIRequest<EmptyPayload>) async throws {
            throw HLError.offline
        }

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.offline
        }
    }

    @Test("taken offline, then taken back")
    func offline() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("card-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let ledger = ResolvedDoseLedger(url: file)
        let outbox = try OutboxQueue(
            inMemory: true, currentOwnerProvider: { "account-a" }, currentAuthTokenProvider: { "token" }
        )
        await outbox.useCipher(OutboxPayloadCipher(keychain: InMemoryKeychain()))
        let store = MedicationsStore(repo: MedicationsRepository(api: OfflineAPI(), outbox: outbox, ownDoseLedger: ledger), swr: nil)
        store.resolvedDoseLedger = ledger
        store.derivedIntakeSynthesisEnabledProvider = { false }
        // A zone in which it is noon now, so the dose lies in today's list.
        let hours = 12 - Int(Date.now.timeIntervalSince1970 / 3600) % 24
        let zone = TimeZone(secondsFromGMT: hours * 3600) ?? .gmt
        store.profileTimeZoneProvider = { zone }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let slot = calendar.startOfDay(for: .now).addingTimeInterval(14 * 3600)
        store.todayIntakes = [MedicationIntake(id: "r-14", medicationId: "m1", scheduledAt: slot, status: .pending)]
        let medication = Medication(
            id: "m1", name: "Lisinopril", dose: "5 mg", schedule: MedicationSchedule(times: [TimeOfDay(hour: 14, minute: 0)]),
            nextDueAt: slot
        )
        let next = {
            MedicationCard.computeNextDose(
                medication: medication, settledSlots: store.plannerResolvedSlots.map(\.scheduledAt),
                openSlots: ActiveMedicationsSection.openSlots(medicationId: "m1", todayIntakes: store.todayIntakes),
                timeZone: zone, now: .now
            )
        }
        #expect(next() == slot)

        let (_, undo) = await store.markIntakeQuickReturningUndo(intakeId: "r-14", status: .taken)
        #expect(next() == slot.addingTimeInterval(24 * 3600))
        try await store.undoIntakeMark(#require(undo))
        #expect(next() == slot)
    }
}
