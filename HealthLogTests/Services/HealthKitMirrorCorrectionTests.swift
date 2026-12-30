#if canImport(HealthKit)
    import Foundation
    import HealthKit
    @testable import HealthLog
    import Testing

    /// A reading changed or deleted on the web or another device, and the copy
    /// of it HealthLog wrote into Apple Health.
    @Suite("Apple Health copies of readings changed elsewhere")
    struct HealthKitMirrorCorrectionTests {
        private static let instant = Date(timeIntervalSince1970: 1_759_250_940)
        private static let now = instant.addingTimeInterval(86400)

        private struct FakeHealth {
            var own: [HKQuantitySample] = []
            var foreignIDs: Set<String> = []
            var authorized = true

            var probe: HealthKitServerMirrorProbe {
                let (own, foreignIDs, authorized) = (own, foreignIDs, authorized)
                return HealthKitServerMirrorProbe(
                    isShareAuthorized: { _ in authorized },
                    existsWithExternalIDs: { ids, _ in !foreignIDs.isDisjoint(with: ids) },
                    ownCopies: { ids, types in
                        own.filter {
                            types.contains($0.quantityType)
                                && ids.contains($0.metadata?[HKMetadataKeyExternalUUID] as? String ?? "")
                        }
                    },
                    ownSamplesNear: { type, instant in
                        own.filter { $0.quantityType == type && abs($0.startDate.timeIntervalSince(instant)) < 1 }
                    }
                )
            }
        }

        private func row(
            _ kind: MetricKind = .weight,
            _ value: MeasurementValue = .scalar(72),
            at instant: Date = Self.instant,
            diastolicID: String? = nil
        ) -> HealthLog.Measurement {
            HealthLog.Measurement(
                id: "srv-1",
                kind: kind,
                recordedAt: instant,
                value: value,
                source: .manual,
                bloodPressureDiastolicId: diastolicID
            )
        }

        /// What HealthLog wrote for `row` at the time.
        private func copy(of row: HealthLog.Measurement, version: Int? = nil) -> [HKQuantitySample] {
            var metadata = HealthKitServerMirrorPlanner.metadata(for: row)
            if let version { metadata[HKMetadataKeySyncVersion] = version }
            return HealthKitService.quantitySamples(for: row, metadata: metadata)
        }

        private func plan(
            _ rows: [HealthLog.Measurement],
            _ health: FakeHealth,
            claimed: Set<String> = []
        ) async -> HealthKitServerMirrorPlanner.Plan {
            await HealthKitServerMirrorPlanner.plan(rows, excluding: claimed, probe: health.probe, now: Self.now)
        }

        @Test("the value was changed elsewhere: the copy is replaced, also when this session wrote it", arguments: [false, true])
        func changedValue(claimed: Bool) async {
            let health = FakeHealth(own: copy(of: row(.weight, .scalar(82))))
            let plan = await plan([row()], health, claimed: claimed ? ["srv-1"] : [])
            #expect(plan.stale.map(\.id) == ["srv-1"])
            #expect(plan.samples.isEmpty, "the replacement writes it, not the plan")
        }

        @Test("the time was changed elsewhere: the copy is replaced")
        func changedTime() async {
            let health = FakeHealth(own: copy(of: row(at: Self.instant.addingTimeInterval(-3600))))
            #expect(await plan([row()], health).stale.count == 1)
        }

        @Test("one half of a pressure is enough", arguments: [(116.0, 90.0), (120.0, 86.0)])
        func changedHalf(systolic: Double, diastolic: Double) async {
            let was = row(.bloodPressure, .bloodPressure(systolic: 116, diastolic: 86), diastolicID: "srv-2")
            let now = row(.bloodPressure, .bloodPressure(systolic: systolic, diastolic: diastolic), diastolicID: "srv-2")
            #expect(await plan([now], FakeHealth(own: copy(of: was))).stale.count == 1)
            #expect(await plan([was], FakeHealth(own: copy(of: was))).stale.isEmpty)
        }

        @Test("nothing changed: nothing is touched, for every kind", arguments: MetricKind.serverMirrorWritableKinds)
        func unchanged(kind: MetricKind) async {
            let reading = row(kind, kind == .bloodPressure ? .bloodPressure(systolic: 116.3, diastolic: 86.7) : .scalar(97.43))
            let plan = await plan([reading], FakeHealth(own: copy(of: reading)))
            #expect(plan.stale.isEmpty)
            #expect(plan.samples.isEmpty)
        }

        @Test("a copy rewritten a moment ago outranks a page that may be older")
        func freshRewriteWins() async {
            let version = Int(Self.now.timeIntervalSince1970) - 30
            let health = FakeHealth(own: copy(of: row(.weight, .scalar(82)), version: version))
            #expect(await plan([row()], health).stale.isEmpty)
            let old = FakeHealth(own: copy(of: row(.weight, .scalar(82)), version: version - 3600))
            #expect(await plan([row()], old).stale.count == 1)
        }

        @Test("a sample of another app is never replaced, and never doubled")
        func foreignSample() async {
            let plan = await plan([row()], FakeHealth(foreignIDs: ["srv-1"]))
            #expect(plan.stale.isEmpty)
            #expect(plan.samples.isEmpty)
        }

        @Test("replacements count toward the limit of a background window")
        func limitCounts() async {
            let rows = (0 ..< 5).map { index in
                HealthLog.Measurement(
                    id: "srv-\(index)", kind: .weight, recordedAt: Self.instant, value: .scalar(72), source: .manual
                )
            }
            let own = rows.flatMap { row -> [HKQuantitySample] in
                let was = HealthLog.Measurement(id: row.id, kind: .weight, recordedAt: Self.instant, value: .scalar(82), source: .manual)
                return copy(of: was)
            }
            let plan = await HealthKitServerMirrorPlanner.plan(
                rows, excluding: [], probe: FakeHealth(own: own).probe, rowLimit: 2, now: Self.now
            )
            #expect(plan.stale.count == 2)
            #expect(plan.unexamined == 3)
        }

        @Test("a deletion elsewhere looks through every type a copy can have")
        func everyType() {
            let types = Set(HealthKitService.everyCopyType)
            for kind in MetricKind.serverMirrorWritableKinds {
                let samples = HealthKitService.quantitySamples(for: HealthKitService.sampleReading(of: kind), metadata: [:])
                #expect(!samples.isEmpty)
                #expect(samples.allSatisfy { types.contains($0.quantityType.identifier) })
            }
            #expect(types.contains(HKCorrelationTypeIdentifier.bloodPressure.rawValue))
        }
    }

    /// `/api/sync/changes`, read on from where the last visit stopped.
    @Suite("Readings deleted elsewhere leave Apple Health", .timeLimit(.minutes(1)))
    @MainActor
    struct ServerChangesFollowTests {
        private static let cursorKey = "hl.healthkit.serverMirror.changes.v1.user-a"

        private final class Writer: AnyHealthKitWriter, ServerDeletionMirroring, HealthHistoryMirrorHolding, @unchecked Sendable {
            private let lock = NSLock()
            private var _removed: [String] = []
            private var _mirrored: [String] = []
            var decides = true
            /// The first week on a new phone.
            var waits = false

            func holdsHistoryMirror() async -> Bool {
                waits
            }

            var removed: [String] {
                lock.withLock { _removed }
            }

            var mirrored: [String] {
                lock.withLock { _mirrored }
            }

            func removeOwnCopies(serverIDs: [String]) async {
                lock.withLock { _removed += serverIDs }
            }

            func mirrorServerMeasurements(_ measurements: [HealthLog.Measurement]) async -> Bool {
                lock.withLock { _mirrored += measurements.map(\.id) }
                return decides
            }

            func write(_: HealthLog.Measurement) async throws {}
            func writeMood(_: MoodEntry) async throws {}
            func deleteMood(id _: String) async throws {}
            func requestMoodAuthorization() async throws {}
            func startMoodImport(repo _: MoodRepository, userID _: String?) async {}
            func stopMoodImport() async {}
            func resetMoodImport() async {}
            func activateBackgroundDeliveries() async throws {}
            func runBackgroundSyncPass() async {}
            func attachUploader(_: MeasurementBatchUploader) async {}
            func attachDeletionReconciler(_: MeasurementDeletionReconciler) async {}
            func setInitialBackfillCutoff(_: Date?) async {}
        }

        private final class Feed: @unchecked Sendable {
            private let lock = NSLock()
            private var pages: [String]
            private var _asked: [[String: String]] = []

            init(_ pages: [String]) {
                self.pages = pages
            }

            var asked: [[String: String]] {
                lock.withLock { _asked }
            }

            func answer(_ query: [(String, String)]) throws -> MeasurementChangesWire {
                let page: String = lock.withLock {
                    _asked.append(Dictionary(query) { _, last in last })
                    return pages.isEmpty ? #"{"cursor":"end","hasMore":false,"cursorExpired":false}"# : pages.removeFirst()
                }
                return try JSONDecoder.hlDefault.decode(MeasurementChangesWire.self, from: Data(page.utf8))
            }
        }

        private static func page(
            _ cursor: String,
            deleted: [String] = [],
            changed: [String] = [],
            hasMore: Bool = false,
            expired: Bool = false
        ) -> String {
            let tombstones = deleted.map { #"{"id":"\#($0)","externalId":null,"syncVersion":2}"# }.joined(separator: ",")
            let upserts = changed.map {
                #"{"id":"\#($0)","externalId":null,"type":"WEIGHT","value":72,"unit":"kg","measuredAt":"2025-09-30T16:49:00.000Z","#
                    + #""source":"MANUAL","notes":null,"appleHealthMirror":true,"syncVersion":2,"updatedAt":"2025-10-01T16:49:00.000Z"}"#
            }.joined(separator: ",")
            return #"{"serverNow":"2025-10-01T16:49:00.000Z","cursor":"\#(cursor)","hasMore":\#(hasMore),"cursorExpired":\#(expired),"#
                + #""changes":{"measurements":{"upserts":[\#(upserts)],"tombstones":[\#(tombstones)]},"mood":{"upserts":[],"tombstones":[]}}}"#
        }

        private func visit(_ feed: Feed, _ writer: Writer, _ defaults: UserDefaults, version: String = "1.50.2") async throws {
            let api = StubAPIClient()
            await api.setHandler { request in
                guard let request = request as? APIRequest<MeasurementChangesWire> else {
                    return MeasurementListWireResponse(measurements: [])
                }
                #expect(request.path == "/api/sync/changes")
                return try feed.answer(request.query)
            }
            KnownServerVersion.record(ServerVersionInfo(version: version), defaults: defaults)
            let store = try MeasurementsStore(
                repo: MeasurementsRepository(api: api, outbox: OutboxQueue(inMemory: true)),
                healthKit: writer,
                userIDProvider: { "user-a" },
                backfillDefaults: defaults,
                serverVersionDefaults: defaults
            )
            let lease = try #require(store.captureAuthenticatedSessionLease())
            await store.followServerChanges(healthKit: writer, lease: lease)
        }

        private func defaults() throws -> UserDefaults {
            try #require(UserDefaults(suiteName: "hl.test.changes.\(UUID().uuidString)"))
        }

        @Test("the first visit starts now; the next takes the deleted copies away and goes on from its place")
        func followsFromNow() async throws {
            let (writer, defaults) = try (Writer(), defaults())
            let first = Feed([Self.page("c1")])
            try await visit(first, writer, defaults)
            #expect(first.asked == [["start": "now"]])
            #expect(writer.removed.isEmpty)

            let second = Feed([Self.page("c2", deleted: ["a", "b"], hasMore: true), Self.page("c3", changed: ["w"])])
            try await visit(second, writer, defaults)
            #expect(second.asked.map { $0["cursor"] } == ["c1", "c2"])
            #expect(writer.removed == ["a", "b"])
            #expect(writer.mirrored == ["w"])
            #expect(defaults.string(forKey: Self.cursorKey) == "c3")
        }

        @Test("an expired place removes nothing and starts over from now")
        func expired() async throws {
            let (writer, defaults) = try (Writer(), defaults())
            defaults.set("old", forKey: Self.cursorKey)
            let feed = Feed([Self.page("x", deleted: ["a"], expired: true), Self.page("n1")])
            try await visit(feed, writer, defaults)
            #expect(feed.asked.last == ["start": "now"])
            #expect(writer.removed.isEmpty)
            #expect(defaults.string(forKey: Self.cursorKey) == "n1")
        }

        @Test("rows the mirror still owes are read again next time")
        func owedRowsKeepThePlace() async throws {
            let (writer, defaults) = try (Writer(), defaults())
            writer.decides = false
            defaults.set("c1", forKey: Self.cursorKey)
            try await visit(Feed([Self.page("c2", changed: ["w"])]), writer, defaults)
            #expect(defaults.string(forKey: Self.cursorKey) == "c1")
        }

        @Test("on a new phone deletions are followed, and a page with changed readings comes again after the week")
        func newPhoneKeepsThePlace() async throws {
            let (writer, defaults) = try (Writer(), defaults())
            writer.waits = true
            defaults.set("c0", forKey: Self.cursorKey)
            let pages = [
                Self.page("c1", deleted: ["a"], hasMore: true), Self.page("c2", changed: ["w"], hasMore: true),
                Self.page("c3", deleted: ["b"])
            ]
            let feed = Feed(pages)
            try await visit(feed, writer, defaults)
            #expect(feed.asked.map { $0["cursor"] } == ["c0", "c1", "c2"], "it reads on")
            #expect(writer.removed == ["a", "b"])
            #expect(defaults.string(forKey: Self.cursorKey) == "c1", "before the page that is still owed")

            writer.waits = false
            let after = Feed(Array(pages.dropFirst()))
            try await visit(after, writer, defaults)
            #expect(after.asked.first?["cursor"] == "c1")
            #expect(writer.mirrored == ["w", "w"])
            #expect(defaults.string(forKey: Self.cursorKey) == "c3")
        }

        @Test("an older server is not asked: it would answer with the whole history")
        func olderServer() async throws {
            let (writer, defaults) = try (Writer(), defaults())
            let feed = Feed([])
            try await visit(feed, writer, defaults, version: "1.47.0")
            #expect(feed.asked.isEmpty)
        }
    }
#endif
