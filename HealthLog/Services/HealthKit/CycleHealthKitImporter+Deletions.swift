import Foundation
#if canImport(HealthKit)
    import HealthKit
#endif

#if canImport(HealthKit)

    // Deletions in Apple Health and the basal body temperature (#181,
    // contract #182 part B §4).
    //
    // A cycle day-log is one row per day under `cycle-hk:<day>`, folded from
    // every foreign sample of that day. A deleted sample comes back as a bare
    // UUID, so ``CycleSampleDayMap`` turns it into its day and type, and the
    // day gets the deleted type's fields rebuilt
    // (`CycleHealthKitImporter+DayRebuild.swift`). A day of which nothing is
    // left, here and at the server, is deleted. The delete goes out after
    // every queued upload for that day left the outbox, because a late
    // re-post of a deleted day revives it.

    extension CycleHealthKitImporter {
        // MARK: - Writes

        /// The writes of one page, reproductive categories and temperatures alike.
        func buildWrites(fromSamples samples: [HKSample], identifier: String) -> [CycleDayLogWrite] {
            if identifier == CycleBasalTemperature.identifier {
                return buildTemperatureWrites(from: samples.compactMap { $0 as? HKQuantitySample })
            }
            return buildWrites(from: samples.compactMap { $0 as? HKCategorySample }, identifier: identifier)
        }

        /// One write per day with the earliest plausible temperature among
        /// `samples`: the basal temperature is taken on waking, before
        /// anything else. The sweep hands it every sample of the touched days,
        /// not only the page (``temperatureWrites(forPage:)``).
        func buildTemperatureWrites(from samples: [HKQuantitySample]) -> [CycleDayLogWrite] {
            let timeZone = profileTimeZone()
            var earliest: [String: (at: Date, celsius: Double)] = [:]
            for sample in samples {
                guard let celsius = CycleBasalTemperature.celsius(of: sample) else { continue }
                let day = Self.dayKey(start: sample.startDate, end: sample.endDate, timeZone: timeZone)
                if let known = earliest[day], known.at <= sample.startDate { continue }
                earliest[day] = (sample.startDate, celsius)
            }
            return earliest.keys.sorted().compactMap { day in
                guard let reading = earliest[day] else { return nil }
                return CycleDayLogWrite(
                    date: day,
                    basalBodyTempC: reading.celsius,
                    loggedAt: Self.loggedAtFormatter.string(from: reading.at),
                    source: "APPLE_HEALTH",
                    externalId: CycleSampleDayMap.externalID(forDay: day)
                )
            }
        }

        private nonisolated(unsafe) static let loggedAtFormatter: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime]
            return f
        }()

        // MARK: - Sample to day

        /// The (sample, day) pairs of the samples that become part of a
        /// day-log: foreign, mapped, plausible. Exactly the samples
        /// ``buildWrites(fromSamples:identifier:)`` folds in.
        func sampleDayPairs(_ samples: [HKSample], identifier: String) -> [(sample: String, day: String)] {
            let timeZone = profileTimeZone()
            return samples.compactMap { sample in
                guard Self.contributesToDayLog(sample, identifier: identifier) else { return nil }
                return (sample.uuid.uuidString, Self.dayKey(start: sample.startDate, end: sample.endDate, timeZone: timeZone))
            }
        }

        static func contributesToDayLog(_ sample: HKSample, identifier: String) -> Bool {
            if let quantity = sample as? HKQuantitySample {
                return identifier == CycleBasalTemperature.identifier && CycleBasalTemperature.celsius(of: quantity) != nil
            }
            guard let category = sample as? HKCategorySample, !HealthKitSampleOwnership.isOwnEcho(category) else { return false }
            let protection = category.metadata?[CycleHealthKitMapping.sexualActivityProtectionMeta] as? Bool
            if case .dayLog = CycleHealthKitMapping.route(identifier: identifier, value: category.value, protectionUsed: protection) {
                return true
            }
            return false
        }

        /// Adds one page's samples to the map, and notes that this phone sends
        /// them. Synchronous on the actor, so two interleaved sweeps never lose
        /// each other's entries.
        func recordSampleDays(_ samples: [HKSample], identifier: String, ownerID: String) {
            let pairs = sampleDayPairs(samples, identifier: identifier)
            guard !pairs.isEmpty else { return }
            sentHere.noteCycle(pairs, type: identifier, ownerID: ownerID)
            var map = sampleDays.load(partitionToken: partitionToken)
            map.record(pairs, identifier: identifier)
            sampleDays.save(map, partitionToken: partitionToken)
        }

        /// Keeps the deleted UUIDs of a page the unseeded map cannot judge
        /// yet. `false` when the map could not be written: the caller then
        /// holds the anchor, so HealthKit reports them again.
        func parkDeletions(_ deletedIDs: [String]) -> Bool {
            guard !deletedIDs.isEmpty else { return true }
            var map = sampleDays.load(partitionToken: partitionToken)
            map.park(deletedIDs)
            return sampleDays.save(map, partitionToken: partitionToken)
        }

        /// `true` once the map knows every cycle sample of this account. An
        /// installation from before 1.7 reads every type once, locally; a
        /// failed read leaves the map unseeded and no deletion is judged.
        func ensureSampleDayMapSeeded() async -> Bool {
            if sampleDays.load(partitionToken: partitionToken).seeded { return true }
            if let running = sampleDaySeed { return await running.value }
            let task = Task { await self.seedSampleDayMap() }
            sampleDaySeed = task
            let seeded = await task.value
            sampleDaySeed = nil
            return seeded
        }

        private func seedSampleDayMap() async -> Bool {
            var pairs: [(identifier: String, pairs: [(sample: String, day: String)])] = []
            for type in Self.readSampleTypes() {
                guard !Task.isCancelled, let samples = try? await allSamples(of: type) else { return false }
                pairs.append((type.identifier, sampleDayPairs(samples, identifier: type.identifier)))
            }
            var map = sampleDays.load(partitionToken: partitionToken)
            map.seed(pairs)
            return sampleDays.save(map, partitionToken: partitionToken)
        }

        private func allSamples(of type: HKSampleType) async throws -> [HKSample] {
            try await withCheckedThrowingContinuation { continuation in
                let query = HKSampleQuery(
                    sampleType: type,
                    predicate: nil,
                    limit: HKObjectQueryNoLimit,
                    sortDescriptors: nil
                ) { _, samples, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: samples ?? [])
                    }
                }
                store.execute(query)
            }
        }

        // MARK: - Deletions

        /// Takes what the deleted samples wrote out of their days
        /// (``correctTouchedDays(requiring:)``). Never holds the cursor: a day
        /// that cannot go now waits in the map.
        func forwardDeletions(_ deletedIDs: [String], requiring lease: HealthSyncAuthenticatedLease) async {
            var map = sampleDays.load(partitionToken: partitionToken)
            let before = map
            adoptEarlierBuild(&map, ownerID: lease.ownerID)
            map.removeDeleted(deletedIDs, sentHere: sentHere.cycleSamples(ownerID: lease.ownerID))
            // Saved whenever a sample left, also when its day keeps another:
            // otherwise the next deletion of that day would still count it.
            if map != before {
                // A map that cannot be written would forget the deletion.
                guard sampleDays.save(map, partitionToken: partitionToken) else { return }
            }
            if map.notesSent {
                AppleHealthPendingDeletions.clear(.cycleDayLog, ownerID: lease.ownerID, defaults: defaults)
            }
            await correctTouchedDays(requiring: lease)
        }

        /// What builds up to 1.8 left behind on this very phone: the samples in
        /// the map were sent from here (the anchors stand behind them, so none
        /// comes again), and the days put aside while the server had no route
        /// are owed. Once, and only where the phone cannot have changed. The map
        /// lies outside every backup and goes with a change of phone; the week
        /// covers a copy that came along all the same.
        func adoptEarlierBuild(_ map: inout CycleSampleDayMap, ownerID: String) {
            guard !map.notesSent, isSettledPhone() else { return }
            let byType = Dictionary(grouping: map.dayBySample) { map.typeBySample[$0.key] ?? CycleSampleDayMap.allTypes }
            for (type, samples) in byType {
                sentHere.noteCycle(samples.map { ($0.key, $0.value) }, type: type, ownerID: ownerID)
            }
            for id in AppleHealthPendingDeletions.pending(.cycleDayLog, ownerID: ownerID, defaults: defaults) {
                guard let day = id.split(separator: ":").last.map(String.init) else { continue }
                map.pendingCorrections[day, default: []].insert(CycleSampleDayMap.allTypes)
            }
            map.notesSent = true
        }

        /// Deletes a day of which nothing is left. A queued day-log for it would
        /// bring it back (contract), so that goes first.
        func deleteDay(_ externalID: String, requiring lease: HealthSyncAuthenticatedLease) async throws {
            _ = await retryQueue?()?.pruneQueuedAppleHealthUploads(.logCycleDayLog, removing: [externalID], ownerUserID: lease.ownerID)
            try lease.requireCurrent()
            try await repo.deleteAppleHealthDayLogs([externalID])
        }
    }

    extension CycleRepository {
        /// `DELETE /api/cycle/day-logs/by-external-ids` (server 1.48.0): soft
        /// delete of this account's Apple Health day-logs. 403
        /// `cycle.disabled` while cycle tracking is off.
        func deleteAppleHealthDayLogs(_ externalIDs: [String]) async throws {
            guard !externalIDs.isEmpty else { return }
            let req: APIRequest<EmptyResponse> = try .delete(
                AppleHealthDeleteDomain.cycleDayLog.path,
                body: ExternalIDBatch(externalIds: externalIDs)
            )
            _ = try await api.send(req)
        }
    }

#endif
