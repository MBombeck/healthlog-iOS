#if canImport(HealthKit) && canImport(SpeziHealthKit)
    import Foundation

    // #300: when the list is asked for, what waits for it, and when what is
    // owed is sent.

    extension AppOwnedHealthCollectionCoordinator {
        /// How long an answer holds. A person who taps "sync now" asks anew.
        static let directSourcesInterval: TimeInterval = 15 * 60

        /// The step before a pass reads anything. An answer that is due is
        /// waited for, at most ``directSourcesLimit``; without one the pass goes
        /// by the last list.
        func askDirectSources(
            _ typeIdentifiers: [String],
            trigger: HealthSyncTrigger,
            lease: HealthSyncAuthenticatedLease
        ) async {
            guard let directSources, !Task.isCancelled,
                  Self.shouldAsk(last: directSourcesAsked, ownerID: lease.ownerID, trigger: trigger, now: .now),
                  let list = await Self.answer(within: directSourcesLimit, directSources),
                  await collector.applyDirectSources(list, typeIdentifiers: typeIdentifiers, requiring: lease) else { return }
            directSourcesAsked = (lease.ownerID, .now)
            if serverListsDirectSources {
                await cursors.noteDirectSourcesKnown(requiring: lease)
            }
        }

        /// A HealthKit delivery asks only while the account has no list yet:
        /// on a new installation the first one arrives before the first pass.
        func askBeforeDelivery(lease: HealthSyncAuthenticatedLease) async {
            guard directSources != nil, serverListsDirectSources,
                  await !cursors.directSourcesKnown(requiring: lease) else { return }
            await askDirectSources(
                Self.serverCollectable(Self.collectedTypeIdentifiers),
                trigger: .observer,
                lease: lease
            )
        }

        /// The types whose history may be walked now. While the server has the
        /// feature and its list was never read, a connection's readings cannot
        /// be told apart, so the types it could bring wait
        /// (``HealthKitDirectAnswerRecord``). The live streams do not: they
        /// start two days back.
        func walkable(
            _ typeIdentifiers: [String],
            trigger: HealthSyncTrigger,
            lease: HealthSyncAuthenticatedLease
        ) async -> [String] {
            guard directSources != nil, serverListsDirectSources,
                  HealthSyncBudget.required(for: trigger).allowsFirstHistoryImport,
                  await cursors.historyWaitsForDirectSources(requiring: lease) else { return typeIdentifiers }
            HLLog.healthKit.info("health history waits for the list of direct connections")
            return typeIdentifiers.filter { !collector.mayLeaveOutDirect($0) }
        }

        /// The last step of a pass.
        func sendDirectGaps(
            _ typeIdentifiers: [String],
            trigger: HealthSyncTrigger,
            lease: HealthSyncAuthenticatedLease
        ) async {
            let budget = HealthSyncBudget.required(for: trigger)
            guard directSources != nil, !Task.isCancelled, budget.allowsFirstHistoryImport else { return }
            await collector.collectDirectGaps(
                typeIdentifiers: typeIdentifiers,
                requiring: lease,
                allowance: .required(for: budget)
            )
        }

        static func shouldAsk(
            last: (ownerID: String, at: Date)?,
            ownerID: String,
            trigger: HealthSyncTrigger,
            now: Date
        ) -> Bool {
            guard trigger != .manual, let last, last.ownerID == ownerID else { return true }
            let age = now.timeIntervalSince(last.at)
            return age < 0 || age >= directSourcesInterval
        }

        /// The first of answer and time limit; the loser is cancelled.
        static func answer(
            within limit: Duration,
            _ ask: @escaping @Sendable () async -> HealthKitDirectSourceList?
        ) async -> HealthKitDirectSourceList? {
            await withTaskGroup(of: HealthKitDirectSourceList?.self) { group in
                group.addTask { await ask() }
                group.addTask {
                    try? await Task.sleep(for: limit)
                    return nil
                }
                defer { group.cancelAll() }
                guard let first = await group.next() else { return nil }
                return first
            }
        }

        private var serverListsDirectSources: Bool {
            KnownServerVersion.hasCapability(HealthKitDirectSource.capability, defaults: defaultsProvider())
        }
    }
#endif
