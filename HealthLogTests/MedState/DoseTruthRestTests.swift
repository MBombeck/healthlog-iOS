import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// **Dose truth, the rest of the audit (AUDIT-REST-DOSIS, Stufe G).**
///
/// The findings that need no device: a slot is named by its `slotInstant`
/// (N4), an alarm by its slot instead of its place in the plan (N2), the
/// reminder top-up waits for AlarmKit (N3), an answer the generation guard
/// drops confirms and cuts nothing (N1), and the app refresh asks to run
/// shortly before the next open dose (M4). Both directions of the rule hold:
/// a dose taken does not read as due, and an open dose keeps its alarm.
@MainActor
@Suite("Dose truth — rest of the audit (N1–N4, M4)", .serialized)
struct DoseTruthRestTests {
    private let berlin = TimeZone(identifier: "Europe/Berlin")!

    private func calendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = berlin
        return calendar
    }

    /// Monday 23 November 2026, Berlin.
    private func monday(_ hour: Int, _ minute: Int) -> Date {
        calendar().date(from: DateComponents(year: 2026, month: 11, day: 23, hour: hour, minute: minute))!
    }

    // MARK: - N4: slot identity in the reminder and alarm path

    @Test("N4: a resolved slot is the row's slotInstant, not its scheduledAt")
    func resolvedSlotReadsSlotInstant() {
        let row = MedicationIntake(
            id: "i1", medicationId: "m1", scheduledAt: monday(8, 0), takenAt: monday(8, 31), status: .taken,
            doseState: ServerDoseState(state: "taken", slotInstant: monday(8, 30))
        )
        let legacy = MedicationIntake(id: "i2", medicationId: "m2", scheduledAt: monday(9, 0), status: .skipped)
        let open = MedicationIntake(
            id: "i3", medicationId: "m3", scheduledAt: monday(8, 0), status: .pending,
            doseState: ServerDoseState(state: "due", slotInstant: monday(8, 30))
        )

        #expect(MedicationReminderCompletion.resolvedSlots(in: [row, legacy, open]) == [
            .init(medicationId: "m1", scheduledAt: monday(8, 30)),
            // A server without the dose state: the scheduled time, as before.
            .init(medicationId: "m2", scheduledAt: monday(9, 0))
        ])
    }

    // MARK: - N2: alarm ids from the slot

    private func twiceDaily() -> Medication {
        let times = [TimeOfDay(hour: 8, minute: 0), TimeOfDay(hour: 20, minute: 0)]
        return Medication(
            id: "m1",
            name: "Med",
            dose: "5 mg",
            schedule: MedicationSchedule(entries: [ScheduleEntry(cadence: .daily, timesOfDay: times, windowStart: times[0])]),
            notificationsEnabled: true,
            active: true
        )
    }

    private func ids(_ planned: [CriticalMedAlarmRouting.PlannedAlarm]) -> [CriticalMedAlarmRouting.PlannedAlarm: UUID] {
        Dictionary(
            zip(planned, CriticalMedAlarmRouting.alarmIDs(medicationID: "m1", planned: planned)).map { ($0, $1) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    @Test("N2: the 20:00 alarm keeps its id when the 08:00 dose is suspended")
    func eveningIdSurvivesMorningSuspension() {
        let medication = twiceDaily()
        let evening = CriticalMedAlarmRouting.PlannedAlarm.weekly(.init(hour: 20, minute: 0, weekdays: []))
        let before = CriticalMedAlarmRouting.plannedAlarms(
            for: medication, now: monday(7, 0), timeZone: berlin, deviceTimeZone: berlin
        )
        let after = CriticalMedAlarmRouting.plannedAlarms(
            for: medication, now: monday(7, 0), timeZone: berlin,
            resolvedSlots: [.init(medicationId: "m1", scheduledAt: monday(8, 0))], deviceTimeZone: berlin
        )
        // The suspension puts next week's single alarm into the plan …
        #expect(after.count == before.count + 1)
        #expect(before.contains(evening) && after.contains(evening))
        // … and the evening alarm, an open dose, keeps its id.
        #expect(ids(before)[evening] != nil)
        #expect(ids(before)[evening] == ids(after)[evening])
    }

    @Test("N2: equal slots share an id, different slots never do")
    func idsFollowTheSlot() {
        let morning = CriticalMedAlarmRouting.PlannedAlarm.weekly(.init(hour: 8, minute: 0, weekdays: [.mon]))
        let morningThursday = CriticalMedAlarmRouting.PlannedAlarm.weekly(.init(hour: 8, minute: 0, weekdays: [.thu]))
        let single = CriticalMedAlarmRouting.PlannedAlarm.fixed(at: monday(8, 0), slot: monday(8, 0))
        let id = { CriticalMedAlarmRouting.alarmID(medicationID: "m1", plan: $0) }
        #expect(id(morning) == id(morning))
        #expect(id(morning) != id(morningThursday), "two entries at one time on other days are two alarms")
        #expect(id(morning) != id(single))
        #expect(CriticalMedAlarmRouting.alarmID(medicationID: "m2", plan: morning) != id(morning))
        #expect(id(morning) != CriticalMedAlarmRouting.snoozeAlarmID(medicationID: "m1"))
    }

    @Test("N2 update path: the index ids of an earlier build are cancelled, every slot keeps an alarm")
    func legacyIndexIdsAreOrphans() {
        let planned = CriticalMedAlarmRouting.plannedAlarms(
            for: twiceDaily(), now: monday(7, 0), timeZone: berlin, deviceTimeZone: berlin
        )
        let desired = Set(CriticalMedAlarmRouting.alarmIDs(medicationID: "m1", planned: planned))
        let legacy = (0 ..< planned.count).map { CriticalMedAlarmRouting.alarmID(medicationID: "m1", slotIndex: $0) }
        let snooze = CriticalMedAlarmRouting.snoozeAlarmID(medicationID: "m1")
        #expect(desired.isDisjoint(with: legacy))

        // The reconcile schedules `desired` first, then sweeps what AlarmKit holds.
        let cancelled = CriticalMedAlarmRouting.orphanIDs(
            existing: legacy + Array(desired) + [snooze],
            desiredScheduledIDs: desired,
            activeMedIDs: ["m1"]
        )
        #expect(Set(cancelled) == Set(legacy))
        #expect(desired.isDisjoint(with: cancelled), "no slot is without its alarm at any point")
        #expect(!cancelled.contains(snooze), "a pending snooze survives the update")
    }

    // MARK: - N3: the top-up waits for AlarmKit

    private actor Events {
        private(set) var log: [String] = []
        func append(_ event: String) {
            log.append(event)
        }
    }

    @Test("N3: the top-up hook returns only once the last alarm reconcile is done")
    func topUpAwaitsAlarmReconcile() async {
        let events = Events()
        let hook = AppContainer.reminderTopUpHook(
            topUp: { await events.append("top-up") },
            settle: {
                try? await Task.sleep(for: .milliseconds(50))
                await events.append("alarms settled")
            }
        )
        await hook()
        #expect(await events.log == ["top-up", "alarms settled"])
    }

    // MARK: - N1: a dropped answer confirms nothing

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

    /// A store with its own ledger file, no network.
    private struct World {
        let store: MedicationsStore
        let ledger: ResolvedDoseLedger
        let url: URL

        func cleanUp() {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(atPath: url.path + ".lock")
            try? FileManager.default.removeItem(atPath: url.path + ".asof")
        }
    }

    private func makeWorld() throws -> World {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dose-rest-\(UUID().uuidString).json")
        let ledger = ResolvedDoseLedger(url: url)
        let store = try MedicationsStore(repo: MedicationsRepository(api: OfflineAPI(), outbox: OutboxQueue(inMemory: true)))
        store.resolvedDoseLedger = ledger
        store.externalTakeLog = ExternalTakeLog(url: nil)
        return World(store: store, ledger: ledger, url: url)
    }

    @Test("N1: an answer the generation guard drops confirms nothing and cuts nothing")
    func droppedAnswerConfirmsNothing() throws {
        let world = try makeWorld()
        defer { world.cleanUp() }
        let store = world.store, ledger = world.ledger
        let now = Date.now
        let earlier = now.addingTimeInterval(-600)
        store.doseConfirmation.asOf = earlier
        // A dose taken on the web, known from its push only.
        ledger.record(ResolvedDose(
            medicationId: "m-web", slotAt: now.addingTimeInterval(-3600), source: "WEB",
            recordedAt: now.addingTimeInterval(-60)
        ))
        let answer = [MedicationIntake(id: "i9", medicationId: "m-web", scheduledAt: now.addingTimeInterval(-3600), status: .pending)]

        // A mark ran while the answer was in flight.
        let loadGeneration = store.currentMutationGeneration
        store.bumpMutationGeneration()
        store.applyFreshTodayIntakes(answer, loadGeneration: loadGeneration, freshAt: now, listAsOf: now)

        #expect(store.doseConfirmation.asOf == earlier, "the dropped answer does not count as confirmed")
        #expect(!store.isDoseStateConfirmed(now: now))
        #expect(ledger.read().map(\.medicationId) == ["m-web"], "the web take stays in the ledger")
        #expect(ledger.listAsOf == nil)
        #expect(store.todayIntakes.isEmpty, "the answer is not on screen")
    }

    @Test("N1 counter-check: an applied answer confirms and cuts as before")
    func appliedAnswerConfirms() throws {
        let world = try makeWorld()
        defer { world.cleanUp() }
        let store = world.store, ledger = world.ledger
        let now = Date.now
        store.doseConfirmation.asOf = now.addingTimeInterval(-600)
        ledger.record(ResolvedDose(
            medicationId: "m-web", slotAt: now.addingTimeInterval(-3600), source: "WEB",
            recordedAt: now.addingTimeInterval(-60)
        ))
        let answer = [MedicationIntake(
            id: "i9", medicationId: "m-web", scheduledAt: now.addingTimeInterval(-3600),
            takenAt: now.addingTimeInterval(-70), status: .taken
        )]

        store.applyFreshTodayIntakes(answer, loadGeneration: store.currentMutationGeneration, freshAt: now, listAsOf: nil)

        #expect(store.doseConfirmation.asOf == now)
        #expect(ledger.read().isEmpty, "the answer speaks for the older entry")
        #expect(store.todayIntakes.map(\.status) == [.taken])
    }

    // MARK: - M4: the refresh asks to run before the next dose

    @Test(
        "M4: the earliest refresh begin, by the next open slot",
        arguments: [
            (5.0, 45.0), // too close: the usual 45 minutes
            (20.0, 10.0), // ten minutes before the slot
            (40.0, 30.0),
            (54.0, 44.0),
            (90.0, 45.0), // further than 45 plus 10: the usual
            (-30.0, 45.0) // a slot behind us asks for nothing
        ]
    )
    func refreshEarliestBegin(slotInMinutes: Double, beginInMinutes: Double) {
        let now = monday(7, 0)
        let begin = BackgroundSyncCoordinator.refreshEarliestBegin(
            now: now, nextOpenSlot: now.addingTimeInterval(slotInMinutes * 60)
        )
        #expect(begin == now.addingTimeInterval(beginInMinutes * 60))
        #expect(begin > now, "never a begin in the past")
    }

    @Test("M4: without an open slot the refresh keeps its 45 minutes")
    func refreshWithoutSlot() {
        let now = monday(7, 0)
        #expect(BackgroundSyncCoordinator.refreshEarliestBegin(now: now, nextOpenSlot: nil) == now.addingTimeInterval(45 * 60))
    }

    @Test("M4: the next open slot is the soonest pending or snoozed dose ahead, never a taken one")
    func nextOpenSlot() {
        let now = monday(7, 0)
        let rows = [
            MedicationIntake(id: "a", medicationId: "m1", scheduledAt: monday(7, 30), takenAt: monday(6, 50), status: .taken),
            MedicationIntake(id: "b", medicationId: "m2", scheduledAt: monday(6, 0), status: .pending),
            MedicationIntake(id: "c", medicationId: "m3", scheduledAt: monday(6, 30), status: .snoozed, snoozedUntil: monday(7, 45)),
            MedicationIntake(
                id: "d", medicationId: "m4", scheduledAt: monday(8, 0), status: .pending,
                doseState: ServerDoseState(state: "upcoming", slotInstant: monday(8, 15))
            )
        ]
        #expect(MedicationsStore.nextOpenSlot(in: rows, now: now) == monday(7, 45))
        #expect(MedicationsStore.nextOpenSlot(in: Array(rows.prefix(2)), now: now) == nil)
        #expect(MedicationsStore.nextOpenSlot(in: [rows[3]], now: now) == monday(8, 15))
    }
}

// swiftlint:enable force_unwrapping
