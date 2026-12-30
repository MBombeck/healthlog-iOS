#if canImport(HealthKit)
    import Foundation
    import HealthKit
    @testable import HealthLog
    import Synchronization
    import Testing

    /// Apple Health answers a type nobody allowed like an empty one. Nothing
    /// that reads may take that for "done".
    @Suite("History after a late permission", .timeLimit(.minutes(2)))
    struct HealthReadProofTests {
        private static let type = CollectorFixture.stepType

        /// A store that shows HealthLog's own samples only until it is allowed
        /// to read: the anchor moves on all the same.
        private final class GatedStore: AnchoredHealthSampleQuerying, HealthSampleHistoryQuerying, Sendable {
            let base: SimulatedHealthStore
            let own: Set<Int>
            private let _allowed = Mutex(false)
            private let _probes = Mutex(0)

            init(_ base: SimulatedHealthStore, own: Set<Int>) {
                self.base = base
                self.own = own
            }

            var allowed: Bool {
                get { _allowed.withLock { $0 } }
                set { _allowed.withLock { $0 = newValue } }
            }

            var probes: Int {
                _probes.withLock { $0 }
            }

            private func visible(_ samples: [HKSample]) -> [HKSample] {
                allowed ? samples : samples.filter { own.contains(SimulatedHealthStore.anchor(of: $0)) }
            }

            private func visible(_ page: AnchoredHealthSamplePage) -> AnchoredHealthSamplePage {
                AnchoredHealthSamplePage(
                    samples: visible(page.samples),
                    deletedObjectCount: page.deletedObjectCount,
                    newAnchor: page.newAnchor,
                    mayHaveMore: page.mayHaveMore
                )
            }

            func page(
                typeIdentifier: String,
                resumingFrom anchor: HKQueryAnchor?,
                notBefore cutoff: Date,
                limit: Int
            ) async throws -> AnchoredHealthSamplePage {
                try await visible(base.page(typeIdentifier: typeIdentifier, resumingFrom: anchor, notBefore: cutoff, limit: limit))
            }

            func page(
                typeIdentifier: String,
                resumingFrom anchor: HKQueryAnchor?,
                within window: HealthSampleDateWindow?,
                limit: Int
            ) async throws -> AnchoredHealthSamplePage {
                try await visible(base.page(typeIdentifier: typeIdentifier, resumingFrom: anchor, within: window, limit: limit))
            }

            func historyPage(typeIdentifier: String, within window: HealthSampleDateWindow, limit: Int?) async throws -> [HKSample] {
                guard !allowed else { return try await base.historyPage(typeIdentifier: typeIdentifier, within: window, limit: limit) }
                let all = try await base.historyPage(typeIdentifier: typeIdentifier, within: window, limit: nil)
                return limit.map { Array(visible(all).prefix($0)) } ?? visible(all)
            }

            func hasForeignSample(typeIdentifier _: String, within window: HealthSampleDateWindow) async throws -> Bool {
                _probes.withLock { $0 += 1 }
                return allowed && base.allRows.contains { !own.contains($0.anchor) && window.contains($0.start) }
            }
        }

        @Test("allowed later, every sample from before arrives, and a further pass sends nothing", arguments: [Set<Int>(), [40, 120, 301]])
        func lateGrant(own: Set<Int>) async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let lease = try CollectorFixture.makeLease(registry: registry)
            let cursors = SplitFixture.cursors(CollectorCursorBacking())
            let key = try await SplitFixture.replayingKey(cursors, type: Self.type, lease: lease)
            let base = SimulatedHealthStore(typeIdentifier: Self.type, rows: SplitFixture.rows(historyDays: 300))
            let store = GatedStore(base, own: own)
            let consumer = RowRecordingConsumer()
            let collector = AnchoredHealthSampleCollector(
                cursors: cursors,
                query: store,
                consumer: consumer,
                history: store,
                pageLimit: 100,
                clock: SplitFixture.clock(),
                isForeign: { !own.contains(SimulatedHealthStore.anchor(of: $0)) }
            )
            func pass() async {
                for _ in 0 ..< 8 {
                    let result = await collector.collect(
                        typeIdentifiers: [Self.type], trigger: .processing, notBefore: .distantPast, requiring: lease
                    ).first
                    if result?.history?.isFinished == true { return }
                }
            }

            await pass()
            #expect(Set(consumer.rows) == own, "nothing else can be seen yet")
            #expect(await cursors.splitState(for: key)?.foreignSeen == false, "own samples prove nothing")
            base.insert(start: SplitFixture.now.addingTimeInterval(-600))
            await pass()

            store.allowed = true
            await pass()
            await pass()
            let foreign = consumer.rows.filter { !own.contains($0) }
            #expect(Set(foreign) == Set(base.allRows.map(\.anchor)).subtracting(own))
            // A full page ends on an instant that more samples may share, so the
            // next one begins with it again. Nothing else goes out twice, and
            // the server answers such a row `duplicate`.
            let repeated = Dictionary(grouping: foreign) { $0 }.filter { $0.value.count > 1 }
            #expect(repeated.values.allSatisfy { $0.count == 2 })
            #expect(repeated.count == base.allRows.count / 100, "one row per full page")
            #expect(await cursors.splitState(for: key)?.foreignSeen == true)

            let (sent, probes) = (consumer.rows.count, store.probes)
            await pass()
            #expect(consumer.rows.count == sent)
            #expect(store.probes == probes, "no more questions once something was seen")
        }

        @Test("a state 1.7.3 wrote is read and left alone")
        func updatedInstall() async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let lease = try CollectorFixture.makeLease(registry: registry)
            let cursors = SplitFixture.cursors(CollectorCursorBacking())
            let key = try await SplitFixture.replayingKey(cursors, type: Self.type, lease: lease)
            let state = try await cursors.establishSplit(for: key, cutoff: .distantPast, requiring: lease)
            var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
            #expect(json.removeValue(forKey: "foreignSeen") != nil)
            let old = try JSONDecoder().decode(HealthSampleSplitState.self, from: JSONSerialization.data(withJSONObject: json))
            #expect(old.foreignSeen == nil)
            #expect(old.historyEnd == state.historyEnd)
        }

        @Test("a first answer without a sample keeps no place", arguments: [
            (read: 0, deleted: 0, isFirst: true, keeps: false), (read: 0, deleted: 0, isFirst: false, keeps: true),
            (read: 3, deleted: 0, isFirst: true, keeps: true), (read: 0, deleted: 1, isFirst: true, keeps: true)
        ])
        func rule(read: Int, deleted: Int, isFirst: Bool, keeps: Bool) {
            #expect(HealthReadProof.keepsAnchor(read: read, deleted: deleted, isFirst: isFirst) == keeps)
        }

        /// Reader → where its place is kept, and by which rule.
        private static let places: [String: (file: String, rule: String)] = [
            "AppleHealthDoseDeletions.swift": ("AppleHealthDoseDeletions.swift", "// deletions only"),
            "ClinicalLabRecordReader.swift": ("ClinicalLabRecordImporter.swift", "HealthReadProof.keepsAnchor"),
            "CycleHealthKitImporter.swift": ("CycleHealthKitImporter+DurableSweep.swift", "HealthReadProof.keepsAnchor"),
            "EcgHealthKitSource.swift": ("EcgSyncCoordinator.swift", "shouldSkipAnchorSave"),
            "HealthKitSampleQuerySources.swift": ("AnchoredHealthSampleCollector+History.swift", "foreignSeen"),
            "HeartHealthEventImporter.swift": ("HeartHealthEventImporter.swift", "HealthReadProof.keepsAnchor"),
            "MoodStateOfMindImporter.swift": ("MoodStateOfMindImporter.swift", "HealthReadProof.keepsAnchor"),
            "NutritionMealReader.swift": ("NutritionMealImporter.swift", "HealthReadProof.keepsAnchor"),
            "WorkoutHealthKitStore.swift": ("WorkoutHealthKitImporter.swift", "shouldSkipAnchorSave")
        ]

        @Test("every anchored reader keeps its place by the rule")
        func everyReaderFollowsTheRule() throws {
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("HealthLog")
            var sources: [String: String] = [:]
            let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
            for case let url as URL in files where url.pathExtension == "swift" {
                sources[url.lastPathComponent] = try String(contentsOf: url, encoding: .utf8)
            }
            let readers = Set(sources.filter { $0.value.contains("HKAnchoredObjectQuery(") }.keys)
            #expect(readers == Set(Self.places.keys), "a new reader needs an answer for \"not allowed yet\"")
            for (reader, place) in Self.places where place.rule.hasPrefix("//") == false {
                #expect(sources[place.file]?.contains(place.rule) == true, "\(reader) → \(place.file)")
            }
        }
    }
#endif
