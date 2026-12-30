import Foundation
@testable import HealthLog
import Testing

/// The rings and the steps on their way into the snapshot (#379).
@Suite("Widget rings: writer (#379)")
@MainActor
struct WidgetRingWriterTests {
    private typealias Board = WidgetRingBoardTests

    private final class Reloads: @unchecked Sendable {
        private let lock = NSLock()
        private var kinds: [String] = []

        func add(_ kind: String) {
            lock.withLock { kinds.append(kind) }
        }

        func take() -> [String] {
            lock.withLock {
                defer { kinds = [] }
                return kinds
            }
        }
    }

    private struct Rig {
        let writer: WidgetSnapshotWriter
        let store: WidgetSnapshotStore
        let reloads: Reloads
    }

    private func make() -> Rig {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rings-\(UUID().uuidString).json")
        let store = WidgetSnapshotStore(url: url)
        let reloads = Reloads()
        let reloader = WidgetTimelineReloader(reload: { reloads.add($0) }, reloadAll: {})
        return Rig(writer: WidgetSnapshotWriter(store: store, reloader: reloader), store: store, reloads: reloads)
    }

    @Test("Unchanged rings write nothing the same day, and once on the next")
    func rings() async {
        let rig = make()
        let (writer, store) = (rig.writer, rig.store)
        writer.refreshRings([Board.ring(.sleep)], calendar: Board.calendar)
        await writer.drainPendingWrites()
        #expect(Set(rig.reloads.take()) == [WidgetKind.healthScore, WidgetKind.overview])

        let later = Board.now.addingTimeInterval(3600)
        writer.refreshRings([Board.ring(.sleep, readAt: later)], calendar: Board.calendar)
        await writer.drainPendingWrites()
        #expect(rig.reloads.take().isEmpty)

        let tomorrow = Board.now.addingTimeInterval(86400)
        writer.refreshRings([Board.ring(.sleep, readAt: tomorrow)], calendar: Board.calendar)
        await writer.drainPendingWrites()
        #expect(!rig.reloads.take().isEmpty)
        #expect(store.read()?.rings.first?.readAt == tomorrow)
    }

    @Test("Until the target ranges are read the stored goal stays")
    func goal() async {
        let rig = make()
        let (writer, store) = (rig.writer, rig.store)
        writer.refreshSteps(Board.steps(4000, goal: 6000), goalIsKnown: true, calendar: Board.calendar)
        writer.refreshSteps(Board.steps(4500, goal: nil), goalIsKnown: false, calendar: Board.calendar)
        await writer.drainPendingWrites()
        #expect(store.read()?.steps?.total == 4500 && store.read()?.steps?.goal == 6000)
        writer.refreshSteps(Board.steps(4500, goal: nil), goalIsKnown: true, calendar: Board.calendar)
        await writer.drainPendingWrites()
        #expect(store.read()?.steps?.goal == nil)
    }

    @Test("Every other write carries the rings and the steps along")
    func carriedAlong() async {
        let rig = make()
        let (writer, store) = (rig.writer, rig.store)
        writer.refreshRings([Board.ring(.sleep)])
        writer.refreshSteps(Board.steps(4000, goal: 6000), goalIsKnown: true)
        writer.refresh(medications: [], derivedIntakes: [], now: Board.now)
        writer.refreshMood(recentMood: .init(score: 4, loggedAt: Board.now), now: Board.now)
        writer.refreshHealthScore(.init(score: 78, band: "green", resolvedAt: Board.now))
        writer.refreshLatestMeasurement(nil, glances: [])
        writer.refreshLatestMeasurement(
            .init(kindRaw: "weight", title: "t", formattedValue: "72", unit: "kg", symbol: "s", recordedAt: Board.now)
        )
        await writer.drainPendingWrites()
        #expect(store.read()?.rings.count == 1 && store.read()?.steps?.total == 4000)
        #expect(rig.reloads.take().contains(WidgetKind.overview))
    }

    @Test("The same score of a new day is written once, so it does not age")
    func scoreOfANewDay() async {
        let rig = make()
        let (writer, store) = (rig.writer, rig.store)
        writer.refreshHealthScore(.init(score: 78, band: "green", resolvedAt: Board.yesterday))
        writer.refreshHealthScore(.init(score: 78, band: "green", resolvedAt: Board.now))
        await writer.drainPendingWrites()
        #expect(store.read()?.healthScore?.resolvedAt == Board.now)
    }
}
