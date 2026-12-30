#if canImport(HealthKit)
    import Foundation
    @testable import HealthLog
    import Testing

    /// Pulse deleted in Apple Health leaves the server too.
    @Suite("Pulse windows emptied in Apple Health", .timeLimit(.minutes(1)))
    struct HRBucketDeletionTests {
        typealias Support = HRBucketSweepTestSupport

        private static let cutover = Support.iso("2026-12-01T00:00:00.000Z")
        private static let now = Support.iso("2026-12-24T12:05:00.000Z")
        private static let open = "2026-12-24T08:00:00.000Z"
        private static let settled = "2026-12-20T08:00:00.000Z"
        private static let stays = "2026-12-20T09:00:00.000Z"

        /// HealthKit as the sweep sees it, with the window iOS 27 may cut.
        private final class Reader: HealthKitHRBucketReading, @unchecked Sendable {
            private let lock = NSLock()
            private var _rows: [HealthKitHRBucketRow]
            var window = HealthReadWindow.unlimited
            /// Pulse of another source is visible: reading is allowed.
            var foreignPulse = true

            init(_ rows: [HealthKitHRBucketRow]) {
                _rows = rows
            }

            var rows: [HealthKitHRBucketRow] {
                get { lock.withLock { _rows } }
                set { lock.withLock { _rows = newValue } }
            }

            func bucketRows(from: Date, to: Date) async throws -> [HealthKitHRBucketRow] {
                rows.filter { $0.bucketStartUTC >= from && $0.bucketStartUTC < to }
            }

            func readableWindow() async -> HealthReadWindow {
                window
            }

            func showsForeignPulse() async -> Bool {
                foreignPulse
            }
        }

        private final class Deletions: MeasurementDeletionReconciler, @unchecked Sendable {
            private let lock = NSLock()
            private var _ids: [String] = []
            private var _failure: HLError?
            private var _computedAt: [Date] = []

            var computedAt: [Date] {
                lock.withLock { _computedAt }
            }

            var ids: [String] {
                lock.withLock { _ids }
            }

            var failure: HLError? {
                get { lock.withLock { _failure } }
                set { lock.withLock { _failure = newValue } }
            }

            func reconcileDeletedExternalIDs(_ ids: [String]) async throws {
                if let failure { throw failure }
                lock.withLock { _ids += ids }
            }

            func reconcileEmptiedStats(_ ids: [String], computedAt: Date) async throws {
                try await reconcileDeletedExternalIDs(ids)
                lock.withLock { _computedAt.append(computedAt) }
            }
        }

        private struct Rig {
            let harness: Support.Harness
            let reader: Reader
            let deletions: Deletions
        }

        private static func start(
            _ starts: [String] = [open, settled, stays],
            settingsOf other: Support.Harness? = nil
        ) async -> Rig {
            let reader = Reader(starts.map { Support.row($0) })
            let deletions = Deletions()
            let harness = Support.harness(service: reader, cutover: cutover, now: now, deletions: deletions, settingsOf: other)
            _ = await harness.coordinator.sync()
            return Rig(harness: harness, reader: reader, deletions: deletions)
        }

        private static func reportDeletion(_ harness: Support.Harness, at date: Date = now) {
            HealthSampleDeletionForwarder.markSweepDays(
                forDeletionsOf: "HKQuantityTypeIdentifierHeartRate",
                count: 1,
                ownerID: Support.user,
                now: date,
                defaults: harness.defaults,
                sentHere: harness.sentHere,
                isSettledPhone: false
            )
        }

        @Test("a reported deletion takes exactly the emptied window back, on an open and on a closed day", arguments: [open, settled])
        func emptiedWindow(start: String) async {
            let rig = await Self.start()
            let harness = rig.harness
            let reader = rig.reader
            let deletions = rig.deletions
            reader.rows.removeAll { $0.bucketStartUTC == Support.iso(start) }
            Self.reportDeletion(harness)
            _ = await harness.coordinator.sync()
            #expect(deletions.ids == [Support.bucketId(start)])
            #expect(harness.ledger.deletionDays.isEmpty)

            // The next deletion somewhere else does not send it again.
            Self.reportDeletion(harness)
            _ = await harness.coordinator.sync()
            #expect(deletions.ids.count == 1)
        }

        @Test("a removal and the windows sent say when they were read, the windows only where the server takes it")
        func readInstant() async {
            let rig = await Self.start([Self.open, Self.stays])
            #expect(rig.harness.api.posted.flatMap(\.self).allSatisfy { $0.computedAt == nil })
            rig.harness.defaults.set(["measurement.stats-computed-at"], forKey: KnownServerVersion.capabilitiesDefaultsKey)
            rig.reader.rows = [Support.row(Self.open, bpm: 90)]
            Self.reportDeletion(rig.harness)
            _ = await rig.harness.coordinator.sync()
            #expect(rig.deletions.computedAt == [Self.now])
            #expect(rig.harness.api.posted.last?.map(\.computedAt) == [Self.now])
        }

        @Test("a deletion that touches no window sent from here does not count as proof for a later one")
        func deletionWithoutOwnWindow() async {
            let harness = await Self.start().harness
            harness.sentHere.forget(ownerID: Support.user, families: [.pulse])
            HealthSampleDeletionForwarder.markSweepDays(
                forDeletionsOf: "HKQuantityTypeIdentifierHeartRate",
                count: 40,
                ownerID: Support.user,
                now: Self.now,
                defaults: harness.defaults,
                sentHere: harness.sentHere,
                isSettledPhone: true
            )
            #expect(!harness.ledger.dirtyDays.isEmpty, "the days are read again")
            #expect(harness.ledger.deletionsReported == 0 && harness.ledger.deletionDays.isEmpty)
        }

        @Test("an empty read without a reported deletion takes nothing away")
        func emptyReadAlone() async {
            let rig = await Self.start()
            let harness = rig.harness
            let reader = rig.reader
            let deletions = rig.deletions
            reader.rows = []
            reader.foreignPulse = false
            _ = await harness.coordinator.sync()
            #expect(deletions.ids.isEmpty)

            // One deleted sample does not empty three windows: reading was
            // switched off right after it.
            Self.reportDeletion(harness)
            _ = await harness.coordinator.sync()
            #expect(deletions.ids.isEmpty)
        }

        @Test("the only pulse deleted is taken back although nothing is left to read")
        func onlyPulse() async {
            let rig = await Self.start([Self.settled])
            rig.reader.rows = []
            rig.reader.foreignPulse = false
            Self.reportDeletion(rig.harness)
            _ = await rig.harness.coordinator.sync()
            #expect(rig.deletions.ids == [Support.bucketId(Self.settled)])
        }

        /// A sample is deleted, the sweep does not get through, and the person
        /// switches reading off. From then on only HealthLog's own copies (a
        /// Withings reading it mirrored) come back.
        @Test("HealthLog's own pulse proves nothing: with reading switched off no window is taken back")
        func ownCopiesAlone() async {
            let rig = await Self.start()
            rig.reader.rows.removeAll { $0.bucketStartUTC == Support.iso(Self.open) }
            Self.reportDeletion(rig.harness)
            rig.deletions.failure = .offline
            _ = await rig.harness.coordinator.sync()
            #expect(!rig.harness.ledger.deletionDays.isEmpty, "still owed")

            rig.reader.rows.removeAll { $0.bucketStartUTC != Support.iso(Self.stays) }
            rig.reader.foreignPulse = false
            rig.deletions.failure = nil
            _ = await rig.harness.coordinator.sync()
            #expect(rig.deletions.ids.isEmpty)
        }

        @Test("an older pulse still readable proves that the empty days are empty")
        func provenByOlderPulse() async {
            let rig = await Self.start()
            rig.reader.rows = []
            Self.reportDeletion(rig.harness)
            _ = await rig.harness.coordinator.sync()
            #expect(rig.deletions.ids.count == 3)
        }

        @Test("what a limited Apple Health window hides is not empty")
        func limitedWindow() async {
            let rig = await Self.start()
            let harness = rig.harness
            let reader = rig.reader
            let deletions = rig.deletions
            reader.rows.removeAll { $0.bucketStartUTC < Support.iso("2026-12-23T00:00:00.000Z") }
            reader.window = .limited(from: Support.iso("2026-12-23T00:00:00.000Z"))
            Self.reportDeletion(harness)
            _ = await harness.coordinator.sync()
            #expect(deletions.ids.isEmpty)
        }

        @Test("a failed removal stays owed; a pulse that comes back is sent again")
        func failureAndReturn() async {
            let rig = await Self.start()
            let harness = rig.harness
            let reader = rig.reader
            let deletions = rig.deletions
            let row = Support.row(Self.open)
            reader.rows.removeAll { $0.bucketStartUTC == row.bucketStartUTC }
            deletions.failure = .offline
            Self.reportDeletion(harness)
            _ = await harness.coordinator.sync()
            #expect(!harness.ledger.deletionDays.isEmpty)

            deletions.failure = nil
            _ = await harness.coordinator.sync()
            #expect(deletions.ids == [Support.bucketId(Self.open)])

            reader.rows.append(row)
            #expect(await harness.coordinator.sync() == 1, "the same values are new again")
        }

        @Test("windows an older build sent are not taken back: nothing says that this phone sent them")
        func updatedInstall() async {
            let rig = await Self.start()
            rig.harness.sentHere.forgetAll()
            #expect(rig.harness.ledger.bucketDays.count == 2, "every day survives the update")
            rig.reader.rows.removeAll { $0.bucketStartUTC != Support.iso(Self.stays) }
            Self.reportDeletion(rig.harness)
            _ = await rig.harness.coordinator.sync()
            #expect(rig.deletions.ids.isEmpty)
        }

        /// iPhone B, set up from a backup of iPhone A: A's settings, an Apple
        /// Health that still fills up, foreign pulse to see, one deletion.
        @Test("a phone set up from a backup takes back only what it sent itself", arguments: [false, true])
        func restoredPhone(owesDeletions: Bool) async {
            let phoneA = await Self.start()
            HealthKitAnchorDeviceBinding.reconcile(defaults: phoneA.harness.defaults, keychain: InMemoryKeychain())
            if owesDeletions {
                // A had a deletion open when the backup was made.
                Self.reportDeletion(phoneA.harness)
                #expect(!phoneA.harness.ledger.deletionDays.isEmpty)
            }
            HealthKitAnchorDeviceBinding.reconcile(defaults: phoneA.harness.defaults, keychain: InMemoryKeychain())

            let own = "2026-12-24T10:00:00.000Z"
            let phoneB = await Self.start([Self.stays, own], settingsOf: phoneA.harness)
            let ledger = phoneB.harness.ledger
            #expect(ledger.bucketDays.count == 2, "the shape of each day travels")
            #expect(ledger.deletionDays.isEmpty && ledger.deletionsReported == 0 && ledger.deletionsSeenAt == nil)
            Self.reportDeletion(phoneB.harness)
            #expect(phoneB.harness.ledger.dirtyDays.isEmpty, "a day A closed is not read again over it")
            _ = await phoneB.harness.coordinator.sync()
            #expect(phoneB.deletions.ids.isEmpty, "not one window of A's")

            phoneB.reader.rows.removeAll { $0.bucketStartUTC == Support.iso(own) }
            Self.reportDeletion(phoneB.harness)
            _ = await phoneB.harness.coordinator.sync()
            #expect(phoneB.deletions.ids == [Support.bucketId(own)])
        }

        @Test("a window without an answer counts as sent, one the server removed does not")
        func windowWithoutAnswer() async {
            let rig = await Self.start([Self.settled])
            rig.harness.api.failure = HLError.offline
            rig.reader.rows.append(Support.row(Self.open))
            _ = await rig.harness.coordinator.sync()
            rig.harness.api.failure = nil
            rig.reader.rows.removeAll { $0.bucketStartUTC == Support.iso(Self.open) }
            Self.reportDeletion(rig.harness)
            _ = await rig.harness.coordinator.sync()
            #expect(rig.deletions.ids == [Support.bucketId(Self.open)])
            let today = HRBucketSyncLedger.day(of: Self.now)
            #expect(rig.harness.sentHere.pulseWindows(of: [today, today - 4], ownerID: Support.user).keys.sorted() == [today - 4])
        }

        @Test("after a data reset the same windows go up again, and days no sweep reaches go up per sample")
        func dataReset() async {
            let rig = await Self.start()
            let harness = rig.harness
            #expect(await harness.coordinator.sync() == 0, "nothing new")
            harness.sentHere.notePulse(
                [Support.iso("2026-12-01T08:00:00.000Z")], day: HRBucketSyncLedger.day(of: Self.cutover), ownerID: Support.user,
                now: Self.now
            )
            HealthDataResetResync.arm(ownerID: Support.user, defaults: harness.defaults)
            #expect(await harness.coordinator.sync() == 3)
            #expect(await harness.coordinator.sync() == 0, "once per reset")
            let cutoverDay = HRBucketSyncLedger.day(of: Self.cutover)
            #expect(harness.sentHere.pulseWindows(of: [cutoverDay], ownerID: Support.user).isEmpty, "the server has none of it")

            HRBucketSyncLedgerStore.update(userId: Support.user, defaults: harness.defaults, now: Self.now) {
                $0.dataResetDay = HRBucketSyncLedger.day(of: Support.iso("2027-06-01T00:00:00.000Z"))
            }
            #expect(!harness.rawGateDrops(Support.iso(Self.settled)))
        }

        @Test("every collected type has exactly one way for its deletion")
        func everyTypeHasOneWay() {
            for type in HealthLogSampleTypeRegistry.knownIdentifiers {
                let ways = [
                    HealthSampleDeletionForwarder.forwardedTypes.contains(type),
                    HealthKitCumulativeTypeConfig.cumulativeIdentifiers.contains(type),
                    HealthSampleDeletionForwarder.sentAsWindows.contains(type)
                ]
                #expect(ways.count(where: \.self) == 1, "\(type)")
            }
        }
    }
#endif
