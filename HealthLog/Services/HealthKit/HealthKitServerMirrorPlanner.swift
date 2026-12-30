import Foundation
#if canImport(HealthKit)
    import HealthKit
#endif

#if canImport(HealthKit)

    /// The three HealthKit reads the server→Apple-Health mirror decides with.
    ///
    /// A value of closures so ``HealthKitServerMirrorPlanner`` runs the live
    /// rules in a unit test: CI has no Health database and no share
    /// authorization, so the planner is fed a fake Health state instead.
    struct HealthKitServerMirrorProbe: Sendable {
        /// Whether this app may write the sample's type.
        var isShareAuthorized: @Sendable (HKQuantitySample) -> Bool
        /// Whether any sample of the type carries one of the ids in
        /// `HKMetadataKeyExternalUUID`.
        var existsWithExternalIDs: @Sendable ([String], HKSampleType) async -> Bool
        /// The copies THIS app wrote for any of the ids, of the given types.
        var ownCopies: @Sendable ([String], Set<HKQuantityType>) async -> [HKQuantitySample] = { _, _ in [] }
        /// Samples THIS app authored of the type, starting within a second of
        /// the instant. Used for the metadata-free fallback.
        var ownSamplesNear: @Sendable (HKQuantityType, Date) async -> [HKQuantitySample]
        /// **1.4 / iOS 27** — the earliest readable date per limited type
        /// (``HealthKitAuthorizedHistoryProviding``). `[:]` = nothing limited,
        /// `nil` = HealthKit could not say. Defaults to "nothing limited".
        var earliestAuthorizedDates: @Sendable (Set<HKObjectType>) async -> [HKObjectType: Date]? = { _ in [:] }
        /// The person's per-type direction from the server
        /// (``HealthKitWriteBackPolicy``). `nil` = not known right now (no
        /// cached answer and the server out of reach). Defaults to "no setting".
        var writeBackPolicy: @Sendable () async -> HealthKitWriteBackPolicy? = { .unrestricted }
    }

    /// The decision half of the server→Apple-Health mirror.
    ///
    /// `HealthKitService.mirrorServerMeasurements` and the create-time write
    /// both route through here, so the rule that decides "already in Apple
    /// Health" exists once. A row is written only when all of these hold:
    ///
    /// 0. **B5 (1.4)** — the person's direction for its kind lets HealthLog
    ///    write it (``HealthKitWriteBackPolicy``; unknown writes nothing),
    /// 1. the server allows the row and its kind has a write type
    ///    (`shouldMirrorFromServer`; MIRROR (1.5): the row's own
    ///    `appleHealthMirror`, the source rule only where the key is missing),
    /// 2. none of its server ids is excluded — claimed by a write in flight on
    ///    this device, or deleted from Apple Health by the user
    ///    (``HealthKitMirrorTombstones``) — and none was seen earlier in the batch,
    /// 3. every sample type is share-authorized,
    /// 4. no sample carries one of its server ids. A copy of ours that no longer
    ///    says what the row says is not "there": the row was changed on the web
    ///    or another device, and the plan names it in ``Plan/stale``
    ///    (``Measurement/serverMirrorLinkageIDs``: the row id, and for blood
    ///    pressure also the diastolic peer an older build stamped),
    /// 5. no sample this app authored has the same type, instant and value —
    ///    the fallback for a sample that lost or never had the id metadata.
    ///
    /// **1.4 / iOS 27 — limited history.** Rules 4 and 5 read "not found" as
    /// "not there", which only holds where the app may read. A person who
    /// grants a recent window hides everything older, including the samples
    /// this mirror wrote earlier, so a row whose sample would end before its
    /// type's boundary is not written at all: the planner cannot tell a missing
    /// sample from a hidden one, and writing would duplicate it. When HealthKit
    /// cannot report the boundary, nothing is written in that pass.
    enum HealthKitServerMirrorPlanner {
        struct Plan {
            /// Samples to save, in candidate order.
            var samples: [HKQuantitySample] = []
            /// What is saved for each reading: its samples, a blood-pressure
            /// pair wrapped in its correlation.
            var readings: [[HKObject]] = []
            /// What is handed to `HKHealthStore.save`.
            var objects: [HKObject] {
                readings.flatMap(\.self)
            }

            /// Server ids of every row the plan writes. The caller keeps them
            /// claimed while the save is in flight.
            var linkageIDs: [String] = []
            /// `false` when the person's direction was not known
            /// and the pass wrote nothing for that reason. The one-shot history
            /// mirror then stays due. An unknown readable window does not
            /// count: it can stay unknown, and the one-shot would then fetch the
            /// whole history again on every refresh.
            var decided = true
            /// Rows whose copy in Apple Health still shows the value or time
            /// from before a change made elsewhere. The caller replaces them.
            var stale: [Measurement] = []
            /// MIRROR (1.5) — rows (readings, not samples) the plan writes.
            var rowCount: Int {
                readings.count
            }

            /// MIRROR (1.5) — candidates the plan never looked at because it
            /// reached its row limit or was told to stop. The next pass sees
            /// them again; the probes skip whatever this one wrote.
            var unexamined = 0
            /// MIRROR (1.5) — `true` when `shouldStop` ended the plan early.
            var stopped = false
        }

        /// The metadata every mirrored sample carries: the server id (dedup and
        /// the import path's echo filter) and the app-origin marker. Each object
        /// adds its own sync identifier when it is built (A6,
        /// ``HealthKitCopySyncIdentity``), the one key a deletion keeps.
        static func metadata(for measurement: Measurement) -> [String: Any] {
            [
                HKMetadataKeyExternalUUID: measurement.id,
                HealthKitSampleOwnership.appOriginMetadataKey: HealthKitSampleOwnership.appOriginMetadataValue
            ]
        }

        /// `rowLimit` caps how many readings one
        /// plan writes (the background pass allows 50), and `shouldStop` is
        /// asked before every candidate (the background window). Both default
        /// to "no bound", which is the foreground page and the history pass.
        /// A bound plan is still whole: every reading in it has all its samples.
        static func plan(
            _ measurements: [Measurement],
            excluding excluded: Set<String>,
            probe: HealthKitServerMirrorProbe,
            rowLimit: Int = .max,
            now: Date = .now,
            shouldStop: @Sendable () -> Bool = { false }
        ) async -> Plan {
            var plan = Plan()
            var seen = excluded
            var compared = Set<String>()
            let eligible = measurements.filter(HealthKitService.shouldMirrorFromServer)
            guard !eligible.isEmpty else { return plan }
            // The person's direction per kind. Not known now: write
            // nothing and say so, the next pass decides.
            guard let policy = await probe.writeBackPolicy() else {
                plan.decided = false
                return plan
            }
            let candidates = eligible.filter { policy.allowsWrite($0.kind) }
            guard !candidates.isEmpty else { return plan }
            // One question per pass, for every type a candidate would write.
            let types = sampleTypes(of: candidates)
            let readable = await probe.earliestAuthorizedDates(types)
            let copies = await probe.ownCopies(
                candidates.flatMap(\.serverMirrorLinkageIDs),
                Set(types.compactMap { $0 as? HKQuantityType })
            )
            let copiesByID = Dictionary(grouping: copies) { $0.metadata?[HKMetadataKeyExternalUUID] as? String ?? "" }
            for (index, measurement) in candidates.enumerated() {
                if plan.rowCount + plan.stale.count >= rowLimit || shouldStop() {
                    plan.stopped = plan.rowCount + plan.stale.count < rowLimit
                    plan.unexamined = candidates.count - index
                    break
                }
                let ids = measurement.serverMirrorLinkageIDs
                // Before the claims: a copy written in this session can be
                // out of date just the same.
                let ours = ids.flatMap { copiesByID[$0] ?? [] }
                if !ours.isEmpty {
                    guard compared.isDisjoint(with: ids) else { continue }
                    compared.formUnion(ids)
                    seen.formUnion(ids)
                    if isStale(measurement, copies: ours, now: now) { plan.stale.append(measurement) }
                    continue
                }
                guard seen.isDisjoint(with: ids) else { continue }
                seen.formUnion(ids)
                let built = HealthKitService.quantitySamples(for: measurement, metadata: metadata(for: measurement))
                guard await isMissing(built, of: measurement, in: readable, probe: probe) else { continue }
                plan.samples.append(contentsOf: built)
                plan.readings.append(HealthKitService.healthObjects(
                    for: measurement,
                    samples: built,
                    metadata: metadata(for: measurement)
                ))
                plan.linkageIDs.append(contentsOf: ids)
            }
            return plan
        }

        /// Rules 3 to 5: may be written, would be seen, and is not there yet.
        private static func isMissing(
            _ built: [HKQuantitySample],
            of measurement: Measurement,
            in readable: [HKObjectType: Date]?,
            probe: HealthKitServerMirrorProbe
        ) async -> Bool {
            guard let first = built.first, built.allSatisfy(probe.isShareAuthorized),
                  !built.contains(where: { isHidden($0, in: readable) }),
                  await !probe.existsWithExternalIDs(measurement.serverMirrorLinkageIDs, first.sampleType) else { return false }
            let own = await probe.ownSamplesNear(first.quantityType, measurement.recordedAt)
            return !isAlreadyPresent(first, among: own)
        }

        /// How long a rewritten copy outranks a row: the page or the history
        /// walk that carries the row can have been read before the change.
        static let rewriteLead: TimeInterval = 10 * 60

        /// Whether `copies`, all of them ours, show another value or time than
        /// the row. A blood pressure is out of date as soon as one half is; a
        /// half without a copy proves nothing.
        static func isStale(_ measurement: Measurement, copies: [HKQuantitySample], now: Date) -> Bool {
            let rewrittenJustNow = copies.contains { copy in
                guard let version = (copy.metadata?[HKMetadataKeySyncVersion] as? NSNumber)?.doubleValue else { return false }
                return version > now.timeIntervalSince1970 - rewriteLead
            }
            guard !rewrittenJustNow else { return false }
            return HealthKitService.quantitySamples(for: measurement, metadata: [:]).contains { sample in
                let sameType = copies.filter { $0.quantityType == sample.quantityType }
                return !sameType.isEmpty && !isAlreadyPresent(sample, among: sameType)
            }
        }

        /// MIRROR (1.5) — the counts of a plan that saved nothing (yet).
        static func outcome(of plan: Plan) -> ServerMirrorWriteOutcome {
            ServerMirrorWriteOutcome(decided: plan.decided, unexamined: plan.unexamined, stopped: plan.stopped)
        }

        /// Saves a plan, or nothing. `isExpired`
        /// is asked once more right before the save: a window that closed while
        /// the plan was probing writes nothing, so a wake never leaves half a
        /// batch behind, and the planned rows wait for the next window. The save
        /// itself is one `HKHealthStore.save` of whole readings (a blood
        /// pressure as its correlation), so it lands complete or not at all.
        ///
        /// Except when HealthKit refuses a value: one such reading refused the
        /// whole save, and with it the history of its kind, on every launch
        /// again. The save is then repeated in halves until the reading stands
        /// alone; it is left out and the others are saved.
        static func commit(
            isolation: isolated (any Actor)? = #isolation,
            _ plan: Plan,
            isExpired: @Sendable () -> Bool,
            save: ([HKObject]) async throws -> Void
        ) async -> ServerMirrorWriteOutcome {
            var outcome = outcome(of: plan)
            guard !plan.readings.isEmpty else { return outcome }
            guard !isExpired() else {
                outcome.stopped = true
                outcome.unexamined += plan.rowCount
                return outcome
            }
            var parts = [plan.readings[...]]
            var saves = 0
            while let part = parts.popLast() {
                guard saves < maxSaves, saves == 0 || !isExpired() else {
                    outcome.stopped = saves < maxSaves
                    outcome.saveFailed = saves >= maxSaves
                    outcome.unexamined += part.count + parts.reduce(0) { $0 + $1.count }
                    break
                }
                saves += 1
                do {
                    try await save(part.flatMap(\.self))
                    outcome.written += part.count
                } catch where isRefusal(error) {
                    if part.count == 1 {
                        outcome.refused += 1
                    } else {
                        let middle = part.index(part.startIndex, offsetBy: part.count / 2)
                        parts += [part[middle...], part[..<middle]]
                    }
                } catch {
                    outcome.saveFailed = true
                    outcome.failureIsTemporary = isTemporary(error)
                    outcome.unexamined += part.count + parts.reduce(0) { $0 + $1.count }
                    // Localized HK error string is operator-grade diagnostics.
                    // swiftlint:disable:next hllog_public_privacy_interpolation
                    HLLog.healthKit.warning(
                        "HK server-mirror write fehlgeschlagen: \(error.localizedDescription, privacy: .public)"
                    )
                    break
                }
            }
            // Counts are operator-grade (no PHI).
            // swiftlint:disable:next hllog_public_privacy_interpolation
            HLLog.healthKit.debug(
                "HK server-mirror: \(outcome.written, privacy: .public) gespiegelt, \(outcome.refused, privacy: .public) von Health abgelehnt."
            )
            return outcome
        }

        /// Saves of one commit at most. One refused reading among ten thousand
        /// takes about thirty.
        static let maxSaves = 400

        /// HealthKit says no to what was handed to it, not to the moment.
        static func isRefusal(_ error: Error) -> Bool {
            (error as? HKError)?.code == .errorInvalidArgument
        }

        static func isTemporary(_ error: Error) -> Bool {
            guard let code = (error as? HKError)?.code else { return false }
            return [
                .errorDatabaseInaccessible, .errorHealthDataUnavailable, .errorHealthDataRestricted, .errorUserCanceled,
                .errorAuthorizationDenied, .errorAuthorizationNotDetermined, .errorNotPermissibleForGuestUserMode
            ].contains(code)
        }

        /// Every sample type the candidates would write.
        private static func sampleTypes(of candidates: [Measurement]) -> Set<HKObjectType> {
            Set(candidates.flatMap { measurement in
                HealthKitService.quantitySamples(for: measurement, metadata: [:]).map { $0.sampleType as HKObjectType }
            })
        }

        /// Whether `sample` would land where an empty Health read proves
        /// nothing (1.4 / iOS 27 limited history).
        static func isHidden(_ sample: HKQuantitySample, in readable: [HKObjectType: Date]?) -> Bool {
            HealthReadWindow(sample.sampleType, in: readable).hidesAbsence(endingAt: sample.endDate)
        }

        /// True when `existing` holds a sample of the same type, within a
        /// second of the same instant, with the same value. The caller passes
        /// only samples this app authored, so a reading another app stored at
        /// the same moment never suppresses a write.
        static func isAlreadyPresent(_ candidate: HKQuantitySample, among existing: [HKQuantitySample]) -> Bool {
            let unit = HealthKitWireConverter.preferredUnit(for: candidate.quantityType.identifier)?.hkUnit
            return existing.contains { sample in
                guard sample.quantityType == candidate.quantityType,
                      abs(sample.startDate.timeIntervalSince(candidate.startDate)) < 1 else { return false }
                guard let unit,
                      sample.quantity.is(compatibleWith: unit),
                      candidate.quantity.is(compatibleWith: unit) else
                {
                    return sample.quantity.compare(candidate.quantity) == .orderedSame
                }
                return abs(sample.quantity.doubleValue(for: unit) - candidate.quantity.doubleValue(for: unit)) < 0.0001
            }
        }
    }

#endif
