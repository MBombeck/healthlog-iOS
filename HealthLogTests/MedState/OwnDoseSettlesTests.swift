import Foundation
@testable import HealthLog
import Testing

/// **A dose taken past the store is done in the store.**
///
/// The widget, the control, the Live Activity, Siri, the alarm and a banner
/// write through the repository. With the app in memory and today's list
/// loaded, nothing told the store: a dose taken at 07:45 on the Lock Screen
/// rang at 08:00, with its "Take" button, and the critical alarm with it.
@MainActor
@Suite("A dose taken on another surface settles its reminder", .serialized)
struct OwnDoseSettlesTests {
    /// Today's list is loaded and names an open dose at 13:00; the hooks are
    /// the app's own.
    private func warm() async throws -> Warm {
        let world = try await WatchWorld()
        let slot = world.today(hour: 13)
        world.wire()
        AppContainer.wireWatchOwnDoses(watch: world.coordinator, medicationsStore: world.store)
        world.server.today = [WatchWorld.row("r-13", at: slot)]
        // What a skip asks for on a server that would write it over a take.
        world.server.history = [(slot, "due")]
        try await world.seedMedications(WatchWorld.daily(hour: 13))
        await world.store.load(force: true)
        await world.settle()
        let hooks = Hooks()
        let before = world.store.onIntakesDidChange
        world.store.onIntakesDidChange = {
            before?()
            hooks.count += 1
        }
        return Warm(world: world, slot: slot, hooks: hooks)
    }

    private final class Hooks {
        var count = 0
    }

    private struct Warm {
        let world: WatchWorld
        let slot: Date
        let hooks: Hooks
    }

    private func isResolved(_ slot: Date, in store: MedicationsStore) -> Bool {
        store.allResolvedSlots.contains { $0.medicationId == "m1" && abs($0.scheduledAt.timeIntervalSince(slot)) < 60 }
    }

    @Test("taken or skipped, saved or queued: the row is settled and everybody is told, once", arguments: [
        IntakeStatus.taken, .skipped
    ], [true, false])
    func settles(status: IntakeStatus, isOnline: Bool) async throws {
        let warm = try await warm()
        let world = warm.world, slot = warm.slot, hooks = warm.hooks
        defer { world.cleanUp() }
        #expect(!isResolved(slot, in: world.store))
        world.server.isOffline = !isOnline
        _ = try? await world.repo.recordFromReminder(medicationId: "m1", scheduledFor: slot, status: status)
        #expect(world.store.todayIntakes.map(\.status) == [status])
        #expect(isResolved(slot, in: world.store), "what the reminder and the alarm are silenced by")
        #expect(hooks.count == 1)
    }

    @Test("a dose without a row in today's list is known as done too, and open again when the write is given up")
    func withoutARow() async throws {
        let warm = try await warm()
        let world = warm.world, hooks = warm.hooks
        defer { world.cleanUp() }
        let tomorrow = world.today(hour: 13).addingTimeInterval(24 * 3600)
        await OwnDoseWrite.onRecorded?(.init(medicationId: "m1", slots: [tomorrow], taken: true))
        #expect(isResolved(tomorrow, in: world.store))
        #expect(hooks.count == 1)
        OwnDoseWrite.onGivenUp?(.init(medicationId: "m1", slots: [tomorrow], taken: true), false)
        #expect(!isResolved(tomorrow, in: world.store))
    }

    @Test("an extra dose settles nothing")
    func extraDose() async throws {
        let warm = try await warm()
        let world = warm.world, slot = warm.slot, hooks = warm.hooks
        defer { world.cleanUp() }
        await OwnDoseWrite.announce(OwnDoseWrite.dose(medicationId: "m1", sent: slot, pin: nil, answered: .noSlot, skipped: false))
        #expect(world.store.todayIntakes.map(\.status) == [.pending])
        #expect(hooks.count < 1, "nobody is told")
    }

    // MARK: - The tap that starts the app

    /// Another medication, with an alarm and a snooze of its own.
    private var other: Medication {
        Medication(
            id: "m2", name: "Metformin", dose: "500 mg", schedule: WatchWorld.daily(hour: 12).schedule,
            notificationsEnabled: true, active: true
        )
    }

    /// The store of a process this tap started: nothing in memory, and on the
    /// disk the medications or not even them.
    @Test("a tap that starts the app never plans alarms or the widget from a list not read yet", arguments: [
        true, false
    ], [true, false])
    func coldStart(isOnline: Bool, hasListOnDisk: Bool) async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        let slot = world.today(hour: 13)
        if hasListOnDisk { try await world.seedMedications([WatchWorld.daily(hour: 13), other]) }
        world.server.today = [WatchWorld.row("r-13", at: slot)]
        world.server.isOffline = !isOnline
        world.wire()

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("cold-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let onDisk = WidgetSnapshotStore(url: file)
        let named = WidgetSnapshot.NextDose(medicationId: "m2", medicationName: "Metformin", doseText: "500 mg", scheduledAt: slot)
        try onDisk.write(WidgetSnapshot(nextDose: named, compliance: .init(scheduled: 2, taken: 0), generatedAt: .now))
        let writer = WidgetSnapshotWriter(store: onDisk, reloader: .init(reload: { _ in }, reloadAll: {}))
        AppContainer.wireWidgetSnapshot(writer: writer, medicationsStore: world.store)
        AppContainer.wireCriticalAlarmIntakeSuspension(medicationsStore: world.store)
        AppContainer.wireWatchOwnDoses(watch: world.coordinator, medicationsStore: world.store)

        var passes: [[String]] = []
        AppContainer.criticalAlarmPassProbe = { passes.append($0.map(\.id)) }
        defer { AppContainer.criticalAlarmPassProbe = nil }
        #expect(!world.store.hasMedicationList)

        _ = try? await world.repo.recordFromReminder(medicationId: "m1", scheduledFor: slot, status: .taken)
        #expect(!passes.contains([]), "an empty pass cancels every alarm and snooze")
        if hasListOnDisk {
            #expect(!passes.isEmpty && passes.allSatisfy { Set($0) == ["m1", "m2"] }, "\(passes)")
            #expect(isResolved(slot, in: world.store), "the dose itself is silenced before the write returns")
        }
        await world.settle()
        await writer.drainPendingWrites()
        #expect(!passes.contains([]))
        if !hasListOnDisk, !isOnline {
            #expect(passes.isEmpty)
            #expect(onDisk.read()?.nextDose == named, "the widget keeps what it knew")
        }
    }

    @Test("signing out and a device that does not plan still clear everything")
    func clearsOnPurpose() async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        var passes: [[String]] = []
        AppContainer.criticalAlarmPassProbe = { passes.append($0.map(\.id)) }
        defer { AppContainer.criticalAlarmPassProbe = nil }
        world.store.reconcileCriticalAlarms()
        #expect(passes.isEmpty, "no list, nothing to plan")
        world.store.localPlanningGate = { false }
        world.store.reconcileCriticalAlarms()
        #expect(passes == [[]])
        world.store.localPlanningGate = nil
        world.store._testForceSet(medications: [other])
        world.store.clearOnLogout()
        #expect(passes.last == [])
        #expect(passes.count == 2)
    }

    /// Whoever writes from the whole list asks for it first.
    @Test("the hooks that plan from the medication list ask whether there is one")
    func plannersAskForTheList() throws {
        let stores = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "HealthLog/Stores")
        let widgets = try String(contentsOf: stores.appending(path: "AppContainer+Widgets.swift"), encoding: .utf8)
        #expect(widgets.contains("medicationsStore.hasListForChange()"))
        let activity = try String(contentsOf: stores.appending(path: "AppContainer+LiveActivity.swift"), encoding: .utf8)
        #expect(activity.contains("medicationsStore.hasMedicationList"))
    }

    /// Every button outside the app goes through the one write that announces
    /// the dose. One that posted by itself would ring again.
    @Test("every dose intent writes through recordFromReminder")
    func intentsUseTheOneWrite() throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "HealthLog/Intents")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasPrefix("Mark") || $0 == "MedicationAlarmIntents.swift" }
        #expect(names.count >= 5)
        for name in names {
            let source = try String(contentsOf: folder.appending(path: name), encoding: .utf8)
            guard source.contains("Repo.") else { continue }
            #expect(source.contains("medicationsRepo.recordFromReminder"), "\(name)")
            for other in ["logIntake", "medicationsRepo.record(", "updateIntake("] {
                #expect(!source.contains(other), "\(name) writes past the announcement")
            }
        }
    }
}
