import Foundation
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif
import SwiftData
import Testing

/// The server words its answers in the interface language, so a stored answer
/// belongs to one. One rule for every key: the row of another language, or of
/// a build that did not say, shows until the new answer is here and is never
/// fresh. Nothing turns empty, and no key keeps two rows.
@Suite("Cache rows belong to the interface language")
struct CacheLanguageTests {
    private struct Named: Codable, Equatable {
        let label: String
    }

    private final class Reach: ReachabilityProviding, @unchecked Sendable {
        let online: Bool

        init(online: Bool) {
            self.online = online
        }

        var isOnlineStream: AsyncStream<Bool> {
            get async { AsyncStream { $0.finish() } }
        }

        func isCurrentlyOnline() async -> Bool {
            online
        }
    }

    private static let key = CacheKey.derivedBatch(token: "READINESS", day: "2026-12-25")

    private static func makeCache() throws -> SWRCache {
        try SWRCache(modelContainer: SWRCache.makeInMemory())
    }

    private static func write(_ label: String, to cache: SWRCache, key: CacheKey = key) async throws {
        try await cache.write(key, payload: JSONEncoder.hlDefault.encode(Named(label: label)))
    }

    /// The row a build before this rule wrote: under the bare key.
    private static func writeOldBuildRow(_ label: String, at date: Date, in container: ModelContainer) throws {
        let context = ModelContext(container)
        try context.insert(CachedSnapshot(
            keyHash: key.persistentHash(in: nil),
            payloadData: JSONEncoder.hlDefault.encode(Named(label: label)),
            updatedAt: date
        ))
        try context.save()
    }

    // MARK: - The rule

    /// The guard. Every case hashes apart per language without saying so
    /// itself; a new case is covered by the same line.
    @Test("every key has its own row per language, a new case included")
    func everyKeyFollowsTheLanguage() throws {
        let keys: [CacheKey] = [
            .medicationsList, .userProfile, .labsResults, .biomarkers, .healthScore, .insightsTargets, .cycleVerdict,
            .derivedMetric(metric: "READINESS", day: "2026-12-25"), Self.key, .insightsHealthStatus(day: "2026-12-25"),
            .sideEffectTaxonomy(medicationID: "m", language: "de")
        ]
        for key in keys {
            let hashes = AppLanguage.allCases.map { language in
                AppLanguage.$pinned.withValue(language) { key.persistentHash }
            }
            #expect(Set(hashes).count == AppLanguage.allCases.count, "\(key.canonicalString)")
            #expect(!hashes.contains(key.persistentHash(in: nil)))
        }
        // One place makes the hash, and it asks for no case.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let cache = root.appendingPathComponent("HealthLog/Cache")
        var hashing: [String] = []
        for file in try FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil) {
            let text = try String(contentsOf: file, encoding: .utf8)
            hashing += Array(repeating: file.lastPathComponent, count: text.components(separatedBy: "SHA256.hash(").count - 1)
        }
        #expect(hashing == ["CacheKey.swift"], "a second way to a row's hash would miss the language")
        let source = try String(contentsOf: cache.appendingPathComponent("CacheKey.swift"), encoding: .utf8)
        #expect(source.contains("persistentHash(in: .current)"))
    }

    // MARK: - A changed language

    @Test("after a change of language the old answer is stale, the new one replaces it, and one row is left")
    func changedLanguage() async throws {
        let cache = try Self.makeCache()
        try await AppLanguage.$pinned.withValue(.de) { try await Self.write("Schlafschuld", to: cache) }
        // Counter-check: in its own language the row is fresh.
        let own = await AppLanguage.$pinned.withValue(.de) { await cache.read(Self.key, as: Named.self) }
        #expect(own?.isStale(per: Self.key) == false && own?.isInAnotherLanguage == false)

        try await AppLanguage.$pinned.withValue(.en) {
            let other = try #require(await cache.read(Self.key, as: Named.self))
            #expect(other.value.label == "Schlafschuld")
            #expect(other.isStale(per: Self.key))

            let coordinator = SWRCoordinator(cache: cache, reachability: Reach(online: true))
            let fresh = try await coordinator.fetchCachingFirst(Self.key, decoding: Named.self) { Named(label: "Sleep debt") }
            #expect(fresh.label == "Sleep debt", "a ten minute old key was served in the old language")
            await coordinator.drainPendingWrites()
            #expect(try await cache.rowCount() == 1)
            let row = try #require(await cache.read(Self.key, as: Named.self))
            #expect(row.value.label == "Sleep debt" && !row.isStale(per: Self.key))
        }
    }

    @Test("an observer paints the old answer first, then the new one; it never sees empty")
    func observerIsNeverEmpty() async throws {
        let cache = try Self.makeCache()
        try await AppLanguage.$pinned.withValue(.de) { try await Self.write("Schlafschuld", to: cache) }
        let seen = await AppLanguage.$pinned.withValue(.en) {
            let coordinator = SWRCoordinator(cache: cache, reachability: Reach(online: true))
            var seen: [String] = []
            for await state in await coordinator.observe(Self.key, decoding: Named.self, fetch: { Named(label: "Sleep debt") }) {
                switch state {
                case .empty: seen.append("empty")
                case let .cached(value, _): seen.append("cached \(value.label)")
                case let .fresh(value): seen.append("fresh \(value.label)")
                case .failed: seen.append("failed")
                }
            }
            return seen
        }
        #expect(seen == ["cached Schlafschuld", "fresh Sleep debt"])
    }

    @Test("offline the old answer stands")
    func offlineKeepsTheOldAnswer() async throws {
        let cache = try Self.makeCache()
        try await AppLanguage.$pinned.withValue(.de) { try await Self.write("Schlafschuld", to: cache) }
        let shown = try await AppLanguage.$pinned.withValue(.en) {
            try await SWRCoordinator(cache: cache, reachability: Reach(online: false))
                .fetchCachingFirst(Self.key, decoding: Named.self) { throw HLError.offline }
        }
        #expect(shown.label == "Schlafschuld")
    }

    // MARK: - The update

    @Test("the row of an earlier build still paints, is asked for again, and goes with the first write")
    func rowOfAnEarlierBuild() async throws {
        let container = try SWRCache.makeInMemory()
        try Self.writeOldBuildRow("before", at: .now, in: container)
        let cache = SWRCache(modelContainer: container)
        let row = try #require(await cache.read(Self.key, as: Named.self))
        #expect(row.value.label == "before" && row.isStale(per: Self.key))
        try await Self.write("after", to: cache)
        #expect(try await cache.rowCount() == 1)
        #expect(await cache.read(Self.key, as: Named.self)?.value.label == "after")
    }

    @Test("a dropped key does not come back in another language")
    func invalidateDropsEveryLanguage() async throws {
        let cache = try Self.makeCache()
        try await AppLanguage.$pinned.withValue(.de) {
            try await Self.write("Schlafschuld", to: cache)
            try await Self.write("bleibt", to: cache, key: .userProfile)
        }
        try await AppLanguage.$pinned.withValue(.en) {
            try await cache.invalidate([Self.key])
            #expect(await cache.read(Self.key, as: Named.self) == nil)
            #expect(await cache.read(.userProfile, as: Named.self)?.value.label == "bleibt")
        }
    }
}
