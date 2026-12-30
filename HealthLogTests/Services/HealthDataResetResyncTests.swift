#if canImport(HealthKit) && canImport(SpeziHealthKit)
    import Foundation
    import HealthKit
    @testable import HealthLog
    import os
    import Testing

    /// "Daten zurücksetzen" uploads Apple Health again (1.7, Alex's decision).
    ///
    /// The reset deletes the server's record, the Apple Health readings
    /// included. The cursors and the day-total cache said "already sent", so up
    /// to 1.6 the record stayed empty for everything older than the reset.
    @Suite("Data reset: Apple Health uploads again", .serialized)
    struct HealthDataResetResyncTests {
        static let type = HKQuantityTypeIdentifier.bodyMass.rawValue

        @Test("an armed reset drops the cursor of every partition once, then disarms")
        func armedResetDropsCursorsOnce() async throws {
            let defaults = try #require(UserDefaults(suiteName: "test.data.reset.\(UUID().uuidString)"))
            let registry = AuthenticatedSessionLeaseRegistry()
            let lease = try CollectorFixture.makeLease(registry: registry)
            let cursors = SplitFixture.cursors(CollectorCursorBacking())
            let key = try await SplitFixture.replayingKey(cursors, type: Self.type, lease: lease)
            try await cursors.save(HKQueryAnchor(fromValue: 42), for: key, requiring: lease)
            _ = try await cursors.establishSplit(for: key, cutoff: .distantPast, requiring: lease)
            try await cursors.save(HKQueryAnchor(fromValue: 77), for: key, requiring: lease)

            #expect(
                await HealthDataResetResync.apply(store: cursors, typeIdentifiers: [Self.type], requiring: lease, defaults: defaults) == 0,
                "nothing happens while no reset is armed"
            )
            #expect(await cursors.anchor(for: key) != nil)

            HealthDataResetResync.arm(ownerID: lease.ownerID, defaults: defaults)
            let reset = await HealthDataResetResync.apply(
                store: cursors,
                typeIdentifiers: [Self.type],
                requiring: lease,
                defaults: defaults
            )

            #expect(reset == 1)
            #expect(await cursors.anchor(for: key) == nil, "the partition walks again like a fresh one")
            #expect(await cursors.splitState(for: key) == nil)
            #expect(HealthDataResetResync.pendingResetID(ownerID: lease.ownerID, defaults: defaults) == nil)

            try await cursors.save(HKQueryAnchor(fromValue: 99), for: key, requiring: lease)
            #expect(await HealthDataResetResync
                .apply(store: cursors, typeIdentifiers: [Self.type], requiring: lease, defaults: defaults) == 0)
            #expect(await cursors.anchor(for: key) != nil, "the next cursor stays")
        }

        @Test("#21: a history page read before a reset does not write its end into the new split")
        func historyCommitAfterResetIsSuperseded() async throws {
            let defaults = try #require(UserDefaults(suiteName: "test.data.reset.\(UUID().uuidString)"))
            let registry = AuthenticatedSessionLeaseRegistry()
            let lease = try CollectorFixture.makeLease(registry: registry)
            let clock = OSAllocatedUnfairLock(initialState: SplitFixture.now)
            let cursors = DurableHealthCursorStore(storage: CollectorCursorBacking().storage, clock: { clock.withLock { $0 } })
            let key = try await SplitFixture.replayingKey(cursors, type: Self.type, lease: lease)
            let first = try await cursors.establishSplit(for: key, cutoff: .distantPast, requiring: lease)

            // The walk commits one page, then reads the next from this state.
            #expect(await cursors.commitHistory(
                page: ScriptedConsumer.accepted,
                reachedBack: first.liveStart.addingTimeInterval(-86400),
                inclusive: false,
                readFrom: first,
                for: key,
                requiring: lease
            ) == .commit)
            let walking = try #require(await cursors.splitState(for: key))

            // While its POST is out, the person resets the data and the next
            // pass lays a new split.
            HealthDataResetResync.arm(ownerID: lease.ownerID, defaults: defaults)
            #expect(await HealthDataResetResync.apply(
                store: cursors,
                typeIdentifiers: [Self.type],
                requiring: lease,
                defaults: defaults
            ) == 1)
            clock.withLock { $0 = $0.addingTimeInterval(3600) }
            let fresh = try await cursors.establishSplit(for: key, cutoff: .distantPast, requiring: lease)

            let late = await cursors.commitHistory(
                page: ScriptedConsumer.accepted,
                reachedBack: walking.historyEnd.addingTimeInterval(-86400),
                inclusive: false,
                readFrom: walking,
                for: key,
                requiring: lease
            )

            #expect(late == .hold(reason: .superseded))
            #expect(await cursors.splitState(for: key)?.historyEnd == fresh.historyEnd, "the new walk starts at its own liveStart")
        }

        @Test("every importer that keeps a note forgets it once per reset, for this account only")
        func everyImporterForgets() throws {
            let defaults = try #require(UserDefaults(suiteName: "test.data.reset.\(UUID().uuidString)"))
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("HealthLog")
            var source = ""
            let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
            for case let url as URL in files where url.pathExtension == "swift" {
                source += try String(contentsOf: url, encoding: .utf8).filter { !$0.isWhitespace }
            }
            let importers = HealthSyncCapability.allCases.filter { $0.afterDataReset == .nextPass }
            #expect(importers.count == 10)
            for importer in importers {
                #expect(source.contains("HealthDataResetResync.owed(by:.\(importer.rawValue),"), "\(importer) never asks")
                #expect(HealthDataResetResync.owed(by: importer, ownerID: "a", defaults: defaults) == nil, "nothing was reset")
            }
            HealthDataResetResync.arm(ownerID: "a", defaults: defaults)
            for importer in importers {
                let owed = try #require(HealthDataResetResync.owed(by: importer, ownerID: "a", defaults: defaults))
                let part = try #require(HealthDataResetResync.owed(by: importer, part: "x", ownerID: "a", defaults: defaults))
                owed.settle()
                #expect(HealthDataResetResync.owed(by: importer, ownerID: "a", defaults: defaults) == nil)
                #expect(HealthDataResetResync.owed(by: importer, part: "x", ownerID: "a", defaults: defaults)?.id == part.id)
                #expect(HealthDataResetResync.owed(by: importer, ownerID: "b", defaults: defaults) == nil)
            }
            HealthDataResetResync.arm(ownerID: "a", defaults: defaults)
            #expect(importers.allSatisfy { HealthDataResetResync.owed(by: $0, ownerID: "a", defaults: defaults) != nil })
        }

        @Test("labs, meals and doses read from the beginning")
        func storesStartOver() throws {
            let suite = "test.data.reset.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            let registry = AuthenticatedSessionLeaseRegistry()
            let lease = try CollectorFixture.makeLease(registry: registry)
            let owner = lease.ownerID

            let labs = ClinicalLabRecordCursorStore(defaults: defaults)
            var lab = ClinicalLabRecordCursor()
            lab.anchor = Data([1])
            labs.save(lab, owner: owner)
            let meals = NutritionMealCursorStore(defaults: defaults)
            var meal = NutritionMealCursor()
            meal.since = SplitFixture.now
            meals.save(meal, owner: owner)
            labs.startOverAfterDataReset(owner: owner)
            #expect(!meals.startOverAfterDataReset(owner: owner))
            #expect(labs.load(owner: owner).anchor != nil, "nothing was reset")

            HealthDataResetResync.arm(ownerID: owner, defaults: defaults)
            labs.startOverAfterDataReset(owner: owner)
            #expect(labs.load(owner: owner).anchor == nil)
            #expect(meals.startOverAfterDataReset(owner: owner))
            #expect(meals.load(owner: owner).since == nil)
            labs.save(lab, owner: owner)
            labs.startOverAfterDataReset(owner: owner)
            #expect(labs.load(owner: owner).anchor != nil, "once")

            let key = try #require(AppleHealthDoseLedger.key(for: lease.owner))
            let doses = AppleHealthDoseLedger(storage: CollectorCursorBacking().storage, key: key, clock: { SplitFixture.now })
            try doses.commit(observed: ["d": SplitFixture.now], accountedFor: ["d"], knownConcepts: ["c"], requiring: lease)
            #expect(doses.readStart() != nil && !doses.settledIdentities().isEmpty)
            try doses.startOver(requiring: lease)
            #expect(doses.readStart() == nil && doses.settledIdentities().isEmpty && doses.knownConcepts() == nil)
            #expect(try !doses.seedFromDateCursorIfNeeded(.now, requiring: lease), "the old watermark is not folded in again")
        }

        @Test("a second reset arms again, and another account is not touched")
        func eachResetArmsOnceMore() throws {
            let defaults = try #require(UserDefaults(suiteName: "test.data.reset.\(UUID().uuidString)"))
            HealthDataResetResync.arm(ownerID: "account-a", defaults: defaults)
            let first = HealthDataResetResync.pendingResetID(ownerID: "account-a", defaults: defaults)
            HealthDataResetResync.arm(ownerID: "account-a", defaults: defaults)
            let second = HealthDataResetResync.pendingResetID(ownerID: "account-a", defaults: defaults)

            #expect(first != nil && second != nil && first != second)
            #expect(HealthDataResetResync.pendingResetID(ownerID: "account-b", defaults: defaults) == nil)
            HealthDataResetResync.finish(first ?? "", ownerID: "account-a", defaults: defaults)
            #expect(HealthDataResetResync.pendingResetID(ownerID: "account-a", defaults: defaults) == second, "never a newer reset")
        }

        @Test("the day totals are forgotten, so the next sweeps send them again")
        func dayTotalsAreForgotten() async throws {
            let harness = try HealthKitStatsDurabilityTests.harness(rows: [HealthKitStatsDurabilityTests.row(0, value: 500)])
            _ = await harness.coordinator.sync(lookbackDays: 7)
            #expect(try await harness.cache.count(ownerUserID: HealthKitStatsDurabilityTests.owner) > 0)
            let postsBefore = harness.api.posts.count

            await harness.coordinator.forgetUploadedTotals(ownerID: HealthKitStatsDurabilityTests.owner)

            #expect(try await harness.cache.count(ownerUserID: HealthKitStatsDurabilityTests.owner) == 0)
            _ = await harness.coordinator.sync(lookbackDays: 7)
            #expect(harness.api.posts.count > postsBefore, "the same day goes out again")
        }
    }
#endif
