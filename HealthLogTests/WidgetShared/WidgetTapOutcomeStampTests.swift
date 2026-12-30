import Foundation
@testable import HealthLog
import Testing

/// A tap in a widget counts until the app has looked at the same thing again.
/// A write about something else says nothing about it (#370, #379).
@Suite("Widget taps: only their own refresh ends them (#379)")
@MainActor
struct WidgetTapOutcomeStampTests {
    private typealias Board = WidgetRingBoardTests

    private let dose = WidgetSnapshot.NextDose(
        medicationId: "med-1", medicationName: "Vitamin D", doseText: "1000 IE", scheduledAt: Board.now
    )
    private let tap = Board.now.addingTimeInterval(60)
    private let later = Board.now.addingTimeInterval(120)

    private func make() throws -> (WidgetSnapshotWriter, WidgetSnapshotStore) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tap-\(UUID().uuidString).json")
        let store = WidgetSnapshotStore(url: url)
        try store.write(WidgetSnapshot(nextDose: dose, compliance: .init(scheduled: 1, taken: 0), generatedAt: Board.now))
        return (WidgetSnapshotWriter(store: store, reloader: .init(reload: { _ in }, reloadAll: {})), store)
    }

    private func doseOutcome(_ snapshot: WidgetSnapshot) -> WidgetDoseOutcomeStore.Kind? {
        WidgetDoseOutcomeStore.applicableKind(
            .init(medicationId: "med-1", scheduledAt: dose.scheduledAt, kind: .recorded, at: tap),
            to: snapshot.nextDose, snapshotGeneratedAt: snapshot.generatedAt, now: later
        )
    }

    private func mood(_ snapshot: WidgetSnapshot) -> Int? {
        WidgetMoodOutcomeStore.apply(
            .init(score: 5, kind: .recorded, at: tap),
            to: snapshot.recentMood, snapshotGeneratedAt: snapshot.moodAsOf, now: later
        ).recentMood?.score
    }

    @Test("A taken dose stays taken while rings, steps, score, readings and mood are written")
    func doseSurvivesOtherWrites() async throws {
        let (writer, store) = try make()
        writer.refreshRings([Board.ring(.sleep, readAt: later)])
        writer.refreshSteps(Board.steps(4000, goal: 6000), goalIsKnown: true)
        writer.refreshHealthScore(.init(score: 78, band: "green", resolvedAt: later))
        writer.refreshLatestMeasurement(
            .init(kindRaw: "weight", title: "t", formattedValue: "72", unit: "kg", symbol: "s", recordedAt: later)
        )
        writer.refreshMood(recentMood: .init(score: 4, loggedAt: later), now: later)
        await writer.drainPendingWrites()

        let snapshot = try #require(store.read())
        #expect(snapshot.steps?.total == 4000 && snapshot.recentMood?.score == 4 && snapshot.healthScore?.score == 78)
        #expect(snapshot.generatedAt == Board.now, "an old dose must not read as fresh")
        #expect(doseOutcome(snapshot) == .recorded)
    }

    @Test("The medication refresh is the app's answer about the dose, and leaves a mood tap alone")
    func medicationRefreshEndsTheDoseTap() async throws {
        let (writer, store) = try make()
        writer.refresh(medications: [], derivedIntakes: [], now: later)
        await writer.drainPendingWrites()
        let snapshot = try #require(store.read())
        #expect(snapshot.generatedAt == later && snapshot.moodAsOf == Board.now)
        #expect(mood(snapshot) == 5)
    }

    @Test("A mood tap survives steps and rings and ends with the next mood the app read")
    func moodTap() async throws {
        let (writer, store) = try make()
        writer.refreshSteps(Board.steps(4000, goal: 6000), goalIsKnown: true)
        writer.refreshRings([Board.ring(.sleep, readAt: later)])
        await writer.drainPendingWrites()
        #expect(try mood(#require(store.read())) == 5)

        writer.refreshMood(recentMood: .init(score: 2, loggedAt: later), now: later)
        await writer.drainPendingWrites()
        #expect(try mood(#require(store.read())) == 2)
    }

    @Test("A snapshot of an older build has one time for both")
    func olderSnapshot() throws {
        let json = #"{"compliance":{"scheduled":1,"taken":1},"generatedAt":"2026-12-01T08:00:00Z"}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let snapshot = try decoder.decode(WidgetSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.moodAsOf == snapshot.generatedAt)
    }
}
