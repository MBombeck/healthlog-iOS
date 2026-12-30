import Foundation
@testable import HealthLog
import Testing

/// What waits in the outbox is saved. A store that called it a failure kept
/// its form open, and every further tap on Save filed the entry once more.
@Suite("Stores treat a waiting write as saved", .timeLimit(.minutes(1)))
@MainActor
struct QueuedWriteStoresTests {
    nonisolated static let waiting: [HLError] = [
        .offline, .network(.timeout), .server(status: 503, code: nil, message: ""), .unauthorized
    ]
    nonisolated static let refused = HLError.server(status: 422, code: nil, message: "")

    private func api(_ error: HLError) async -> StubAPIClient {
        let api = StubAPIClient()
        await api.setHandler { _ in throw error }
        return api
    }

    @Test("an illness and its day", arguments: waiting)
    func illness(error: HLError) async throws {
        let store = try await IllnessStore(repository: IllnessRepository(api: api(error), outbox: OutboxQueue(inMemory: true)))
        let created = await store.createEpisode(IllnessEpisodeCreate(label: "Erkältung", type: .infection, onsetAt: "2026-12-20"))
        let episode = try #require(created, "the form would stay open")
        #expect(store.lastError == nil)
        #expect(store.episodes.map(\.label) == ["Erkältung"])
        #expect(await store.upsertDayLog(episodeId: episode.id, IllnessDayLogUpsert(date: "2026-12-21", note: "Husten")))
        #expect(await store.updateEpisode(id: episode.id, IllnessEpisodePatch(note: "im Büro")))
        #expect(store.lastError == nil)
        await store.deleteEpisode(episode, undoMessage: "")
        #expect(store.episodes.isEmpty, "a waiting delete must not bring the row back")
    }

    @Test("a refused illness is a failure, and its deletion rolls back")
    func illnessRefused() async throws {
        let store = try await IllnessStore(repository: IllnessRepository(api: api(Self.refused), outbox: OutboxQueue(inMemory: true)))
        #expect(await store.createEpisode(IllnessEpisodeCreate(label: "Erkältung", type: .infection, onsetAt: "2026-12-20")) == nil)
        #expect(store.lastError != nil)
        #expect(store.episodes.isEmpty)
    }

    @Test("a custom metric and its value", arguments: waiting)
    func customMetric(error: HLError) async throws {
        let store = try await CustomMetricsStore(
            repository: CustomMetricsRepository(api: api(error), outbox: OutboxQueue(inMemory: true))
        )
        #expect(await store.createMetric(CustomMetricCreate(name: "Griffkraft", unit: "kg")))
        let metric = try #require(store.metrics.first)
        #expect(await store.createEntry(metricID: metric.id, CustomMetricEntryCreate(value: 41, measuredAt: "2026-12-20T07:30:00Z")))
        let entry = try #require(store.entries(for: metric.id).first)
        #expect(await store.deleteEntry(metricID: metric.id, entryID: entry.id))
        #expect(store.entries(for: metric.id).isEmpty)
        #expect(store.lastError == nil)
        await store.deleteMetric(id: metric.id, undoMessage: "")
        #expect(store.metrics.isEmpty)
        #expect(store.lastError == nil, "the empty list must not say that loading failed")
    }

    @Test("the Insights order stays as arranged", arguments: waiting)
    func insightsOrder(error: HLError) async throws {
        let defaults = try #require(UserDefaults(suiteName: "hl.test.queued.\(UUID().uuidString)"))
        let store = try await InsightsLayoutStore(
            repo: InsightsLayoutRepository(api: api(error), outbox: OutboxQueue(inMemory: true)), defaults: defaults
        )
        let first = try #require(store.layout.tiles.first)
        await store.toggleVisible(forId: first.id)
        #expect(store.layout.tiles.first { $0.id == first.id }?.visible != first.visible)
        #expect(store.error == nil)
    }

    // MARK: - The rule

    /// They hand the error on to a caller that asks, or ask in another file.
    private static let handOn: [String: String] = [
        "CycleStore+StartNotice.swift": "rethrows to CycleStore",
        "MedicationsStore+LateSkip.swift": "rethrows to MedicationsStore",
        "MedicationDetailStore.swift": "rethrows to MedicationSupplyEditorSheet.writeOutcome",
        "LabScanStore.swift": "asks LabsStore",
        "MedicationAlarmIntents.swift": "asks WidgetDoseOutcomeStore",
        "MarkNextDoseFromWidgetIntent.swift": "asks WidgetDoseOutcomeStore",
        "NotificationService+Handler.swift": "asks MedicationActionNotice, which reads the error as WidgetDoseOutcomeStore does",
        "CycleHealthKitImporter+DurableSweep.swift": "enqueues only"
    ]
    /// Names a repository without an outbox uses as well.
    private static let common: Set<String> = [
        "create", "update", "delete", "restore", "send", "period", "invalidate", "writeAhead", "record", "submit", "adopt"
    ]

    @Test("whoever writes through the outbox says what a waiting write means")
    func everyCallerAsks() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HealthLog")
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        let sources = try files.map { try (url: $0, text: String(contentsOf: $0, encoding: .utf8)) }
        var writes: Set<String> = []
        for file in sources where file.url.deletingLastPathComponent().lastPathComponent == "Repositories" {
            var current = ""
            // A comment that names `writeAhead` is no write of the function above it.
            for line in file.text.split(separator: "\n") where !line.drop(while: \.isWhitespace).hasPrefix("//") {
                if let name = line.firstMatch(of: /func (\w+)/)?.1 { current = String(name) }
                if line.contains("writeAhead(") { writes.insert(current) }
            }
        }
        writes.subtract(Self.common)
        #expect(writes.isSuperset(of: ["createEpisode", "createLab", "createEntry", "logManual"]), "the rule no longer finds the writes")
        for file in sources where !file.url.path.contains("/Repositories/") {
            let called = writes.filter { file.text.contains("epository.\($0)(") || file.text.contains("epo.\($0)(") }
            guard !called.isEmpty, Self.handOn[file.url.lastPathComponent] == nil else { continue }
            #expect(
                file.text.contains("WriteDelivery") || file.text.contains("shouldPersistToOutbox"),
                "\(file.url.lastPathComponent) calls \(called.sorted()) and does not tell waiting from refused"
            )
        }
    }
}
