#if canImport(HealthKit)
    import Foundation
    import HealthKit

    // #300: readings that reach HealthLog without Apple Health.
    //
    // Every page of every leg passes `leavingOutDirect` on its way to the
    // consumer. It takes out the readings of an app the account has connected
    // directly, for exactly the types and the time that connection covers, and
    // writes down that it did before the page can commit. The cursor then moves
    // as usual. When the connection ends, what was left out is owed
    // (`HealthKitDirectSourceState`), and `collectDirectGaps` sends it.
    //
    // Two groups are never touched. The summed types (steps, energy, …) and
    // heart rate do not travel as samples but as totals and averages that
    // HealthKit forms over every app; taking an app out would change numbers the
    // person knows. The server shows one source per day for them anyway.

    extension AnchoredHealthSampleCollector {
        /// Whether a type travels as single samples at all.
        nonisolated func mayLeaveOutDirect(_ typeIdentifier: String) -> Bool {
            !historyOwnedElsewhere(typeIdentifier) && typeIdentifier != HealthKitHRBucketRow.hkIdentifier
        }

        /// Hands `samples` to `consume` without those a direct connection
        /// delivers.
        func leavingOutDirect(
            _ samples: [HKSample],
            ofType typeIdentifier: String,
            requiring lease: HealthSyncAuthenticatedLease,
            _ consume: ([HKSample]) async -> HealthSyncPageOutcome
        ) async -> HealthSyncPageOutcome {
            guard !samples.isEmpty, mayLeaveOutDirect(typeIdentifier),
                  let key = lease.cursorKey(typeIdentifier: typeIdentifier) else { return await consume(samples) }
            let origins = samples.map { HealthSampleOrigin(app: appKey($0), start: $0.startDate, end: $0.endDate) }
            let left = await cursors.leaveOutDirect(origins, for: key, requiring: lease)
            guard !left.isEmpty else { return await consume(samples) }

            // An app that is left out is still alive (#298).
            HealthKitSourceLogStore.note(left.map { samples[$0] }, ownerID: lease.ownerID)
            let outcome = await consume(samples.indices.filter { !left.contains($0) }.map { samples[$0] })
            if HealthSyncCursorPolicy.installed.decide(outcome) == .commit {
                await MainActor.run {
                    HKSyncDiagnostics.shared.recordDirectlyConnected(identifier: typeIdentifier, samples: left.count)
                }
            }
            return outcome
        }

        func consumeHistoryPage(
            _ samples: [HKSample],
            ofType typeIdentifier: String,
            requiring lease: HealthSyncAuthenticatedLease
        ) async -> HealthSyncPageOutcome {
            await leavingOutDirect(samples, ofType: typeIdentifier, requiring: lease) { samples in
                await consumer.consumeHistory(samples, ofType: typeIdentifier, requiring: lease)
            }
        }

        /// Takes the server's list for every type of the account. `false`: a
        /// record did not take it, so the list has to be asked for again.
        @discardableResult
        func applyDirectSources(
            _ list: HealthKitDirectSourceList,
            typeIdentifiers: [String],
            requiring lease: HealthSyncAuthenticatedLease
        ) async -> Bool {
            var taken = true
            for typeIdentifier in typeIdentifiers where mayLeaveOutDirect(typeIdentifier) {
                guard let key = lease.cursorKey(typeIdentifier: typeIdentifier) else { continue }
                let applied = await cursors.applyDirectSources(
                    HealthKitDirectSource.windows(for: typeIdentifier, in: list.sources),
                    isUnsupported: list.isUnsupported,
                    mayStillList: list.mayStillList,
                    for: key,
                    requiring: lease
                )
                taken = taken && applied
            }
            return taken
        }

        /// What one walk over the owed spans did.
        struct DirectGapResult: Sendable, Equatable {
            /// Pages with readings the server took.
            var acceptedPages = 0
            /// Nothing that Apple Health lets the app read is owed any more.
            var isFinished = false
        }

        /// Sends what is owed since a direct connection ended, newest first,
        /// within `allowance`. A page the server did not take leaves the span as
        /// it was; the next pass goes on there.
        @discardableResult
        func collectDirectGaps(
            typeIdentifiers: [String],
            requiring lease: HealthSyncAuthenticatedLease,
            allowance: HealthSampleHistoryBudget
        ) async -> DirectGapResult {
            var result = DirectGapResult()
            guard let history, allowance.pagesPerType > 0 else { return result }
            var open = false
            let deadline = clock.uptime() + allowance.timeBudget
            for typeIdentifier in typeIdentifiers where mayLeaveOutDirect(typeIdentifier) {
                guard let key = lease.cursorKey(typeIdentifier: typeIdentifier),
                      await cursors.permitsCollection(for: key),
                      await cursors.directSources(for: key)?.gaps.isEmpty == false else { continue }
                let readable = await readWindows(for: [typeIdentifier])[typeIdentifier] ?? .unlimited
                var pages = 0
                while pages < allowance.pagesPerType,
                      interruption(lease: lease, deadline: deadline) == nil,
                      let gap = await cursors.directSources(for: key)?.gaps.first(where: { Self.canRead($0, within: readable) })
                {
                    pages += 1
                    guard let sent = await walkDirectGap(gap, history, key, readable: readable, lease: lease) else { return result }
                    if sent > 0 { result.acceptedPages += 1 }
                }
                let owed = await cursors.directSources(for: key)?.gaps ?? []
                open = open || owed.contains { Self.canRead($0, within: readable) }
            }
            result.isFinished = !open
            return result
        }

        /// Where the walk of a gap may go: Apple Health can keep older readings
        /// back (iOS 27). They stay owed until it shares them again.
        private static func floor(of gap: HealthKitDirectSourceState.Gap, within readable: HealthReadWindow) -> Date {
            guard case let .limited(from) = readable else { return gap.start }
            return max(gap.start, from)
        }

        private static func canRead(_ gap: HealthKitDirectSourceState.Gap, within readable: HealthReadWindow) -> Bool {
            guard readable != .unknown else { return false }
            guard let end = gap.end else { return true }
            let floor = floor(of: gap, within: readable)
            return end > floor || (end == floor && gap.endInclusive)
        }

        /// One page and how many readings it sent. `nil` stops the run: nothing
        /// more gets through now.
        private func walkDirectGap(
            _ gap: HealthKitDirectSourceState.Gap,
            _ history: any HealthSampleHistoryQuerying,
            _ key: HealthSyncCursorKey,
            readable: HealthReadWindow,
            lease: HealthSyncAuthenticatedLease
        ) async -> Int? {
            let floor = Self.floor(of: gap, within: readable)
            let window = HealthSampleDateWindow(start: floor, end: gap.end, endInclusive: gap.endInclusive)
            guard let step = try? await readHistoryStep(history, key.typeIdentifier, window: window, floor: floor) else {
                return nil
            }
            // The other apps' readings in the span were never left out.
            let owed = step.samples.filter { appKey($0) == gap.app }
            let outcome = await consumeHistoryPage(owed, ofType: key.typeIdentifier, requiring: lease)
            let decision = await cursors.settleDirectGap(
                gap,
                page: outcome,
                reachedBack: step.nextEnd,
                inclusive: step.nextInclusive,
                for: key,
                requiring: lease
            )
            if case let .hold(reason) = decision {
                logHold(key, reason: reason)
                return nil
            }
            return owed.count
        }
    }

    /// Who wrote a sample, when it starts and when it ends.
    struct HealthSampleOrigin: Sendable, Equatable {
        let app: String?
        let start: Date
        let end: Date
    }

    extension DurableHealthCursorStore {
        static let directSuffix = ".direct"

        func directSources(for key: HealthSyncCursorKey) -> HealthKitDirectSourceState? {
            guard let state = readSibling(HealthKitDirectSourceState.self, suffix: Self.directSuffix, for: key),
                  state.version == HealthKitDirectSourceState.formatVersion else { return nil }
            return state
        }

        /// The indexes of `origins` to leave out, written down before this
        /// returns. A record that cannot be written leaves nothing out: a
        /// reading sent twice is a row too many, one forgotten is gone.
        func leaveOutDirect(
            _ origins: [HealthSampleOrigin],
            for key: HealthSyncCursorKey,
            requiring lease: HealthSyncAuthenticatedLease
        ) -> Set<Int> {
            guard lease.isCurrent, lease.ownerID == key.ownerID, let state = directSources(for: key), !state.rules.isEmpty else {
                return []
            }
            var next = state
            var left: Set<Int> = []
            for (index, origin) in origins.enumerated() where state.leavesOut(app: origin.app, end: origin.end) {
                guard let app = origin.app else { continue }
                next.noteLeftOut(app: app, start: origin.start)
                left.insert(index)
            }
            guard next != state else { return left }
            return writeSiblingVerified(next, suffix: Self.directSuffix, for: key) ? left : []
        }

        /// Takes the current windows for one type. `false`: the write did not
        /// verify, the next answer tries again.
        func applyDirectSources(
            _ windows: [String: [HealthKitDirectWindow]],
            isUnsupported: Bool = false,
            mayStillList: (String) -> Bool = { _ in false },
            for key: HealthSyncCursorKey,
            requiring lease: HealthSyncAuthenticatedLease
        ) -> Bool {
            guard lease.isCurrent, lease.ownerID == key.ownerID else { return false }
            let state = directSources(for: key) ?? HealthKitDirectSourceState()
            var next = state
            next.apply(windows, at: clock(), isUnsupported: isUnsupported, mayStillList: mayStillList)
            return next == state || writeSiblingVerified(next, suffix: Self.directSuffix, for: key)
        }

        /// "Daten zurücksetzen": the readings a connection had brought are gone
        /// from the server as well. Runs before ``resetCursorOnce(_:for:requiring:)``
        /// and once per reset, like it.
        func resetDirectSourcesOnce(
            _ resetID: String,
            for key: HealthSyncCursorKey,
            requiring lease: HealthSyncAuthenticatedLease
        ) throws {
            try lease.requireCurrent()
            guard lease.ownerID == key.ownerID else { throw HealthSyncCursorStoreError.partitionOwnerMismatch }
            guard !hasApplied(reset: resetID, for: key) else { return }
            let next = (directSources(for: key) ?? HealthKitDirectSourceState()).afterReset(at: clock())
            guard writeSiblingVerified(next, suffix: Self.directSuffix, for: key) else {
                throw HealthSyncCursorStoreError.writeNotVerified
            }
        }

        // MARK: - Whether the list is known

        /// Not a type: the account's own record beside the partitions.
        private static let directAnswerName = "direct-connections"

        private func directAnswer(for lease: HealthSyncAuthenticatedLease) -> (HealthSyncCursorKey, HealthKitDirectAnswerRecord)? {
            guard lease.isCurrent, let key = lease.cursorKey(typeIdentifier: Self.directAnswerName) else { return nil }
            return (key, readSibling(HealthKitDirectAnswerRecord.self, suffix: Self.directSuffix, for: key) ?? .init())
        }

        func directSourcesKnown(requiring lease: HealthSyncAuthenticatedLease) -> Bool {
            directAnswer(for: lease)?.1.answered ?? false
        }

        func noteDirectSourcesKnown(requiring lease: HealthSyncAuthenticatedLease) {
            guard let (key, record) = directAnswer(for: lease), !record.answered else { return }
            _ = writeSiblingVerified(HealthKitDirectAnswerRecord(answered: true), suffix: Self.directSuffix, for: key)
        }

        /// Whether history has to wait for the first list. The first call
        /// starts the clock.
        func historyWaitsForDirectSources(requiring lease: HealthSyncAuthenticatedLease) -> Bool {
            guard let (key, stored) = directAnswer(for: lease) else { return false }
            let now = clock()
            guard stored.historyWaits(at: now) else { return false }
            guard stored.waitingSince == nil else { return true }
            // A clock that cannot be written would never run out.
            return writeSiblingVerified(HealthKitDirectAnswerRecord(waitingSince: now), suffix: Self.directSuffix, for: key)
        }

        /// Commits one page of a gap by the rule every page follows, and only
        /// against the record the page was read from.
        func settleDirectGap(
            _ gap: HealthKitDirectSourceState.Gap,
            page outcome: HealthSyncPageOutcome,
            reachedBack end: Date,
            inclusive: Bool,
            for key: HealthSyncCursorKey,
            requiring lease: HealthSyncAuthenticatedLease
        ) -> HealthSyncCommitDecision {
            if let refusal = lease.refusal { return .hold(reason: refusal.holdReason) }
            let decision = HealthSyncCursorPolicy.required.decide(outcome)
            guard decision == .commit else { return decision }
            guard lease.ownerID == key.ownerID, var state = directSources(for: key), state.gaps.contains(gap) else {
                return .hold(reason: .superseded)
            }
            state.settle(gap, reachedBack: end, inclusive: inclusive)
            return writeSiblingVerified(state, suffix: Self.directSuffix, for: key)
                ? .commit : .hold(reason: .retryPersistenceFailed)
        }
    }

    extension HKSyncDiagnostics {
        /// Readings of an app that is connected directly. They count as read
        /// and handed off: they are on the server, by the other way.
        func recordDirectlyConnected(identifier: String, samples: Int, at date: Date = Date()) {
            recordObservation(
                identifier: identifier,
                samplesRead: samples,
                samplesUploaded: 0,
                samplesHandedOff: samples,
                samplesDirect: samples,
                anchorAdvanced: true,
                at: date
            )
        }
    }
#endif
