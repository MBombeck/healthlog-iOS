import Foundation
@testable import HealthLog
import Testing

/// Which answer stands under which word (#289): a late one is dropped, and
/// nothing on screen speaks of a word that has not been searched yet. The
/// server and the waits are held by hand, so every step is certain to have
/// happened when it is looked at.
@Suite("Record search, late and held back answers")
@MainActor
struct RecordSearchAnswerOrderTests {
    private static let pause: Duration = .milliseconds(300)
    private static let standIn = pause + RecordSearchStore.patience

    private static func makeStore(
        _ api: HeldSearchAPI,
        waits: HeldWaits = HeldWaits(holding: []),
        sharedRecord: AccountAccessEntry? = nil
    ) -> RecordSearchStore {
        RecordSearchStore(
            repository: RecordSearchRepository(api: api),
            sharedRecord: { sharedRecord },
            pause: pause,
            wait: { await waits.wait($0) }
        )
    }

    private static func answer(_ title: String, more: Bool = false) -> RecordSearchAnswer {
        let hit = RecordSearchHit(
            id: "visit:\(title)", kind: .visit, title: RecordSearchText(text: title), path: "/checkups?visit=a1"
        )
        return RecordSearchAnswer(groups: [RecordSearchGroup(kind: .visit, hits: [hit], hasMore: more)])
    }

    private static let failure = HLError.server(status: 500, code: nil, message: "")

    /// A store with the hits for "knie" on screen.
    private static func answeredKnee(_ api: HeldSearchAPI, waits: HeldWaits, more: Bool = false) async -> RecordSearchStore {
        let store = makeStore(api, waits: waits)
        store.query = "knie"
        let running = store.task
        await api.sent(1)
        await api.answer(0, .success(answer("Knie", more: more)))
        await running?.value
        return store
    }

    // MARK: - Late answers

    @Test("an answer that lands after sign-out is dropped", arguments: [true, false])
    func afterSignOut(succeeds: Bool) async {
        let api = HeldSearchAPI()
        let store = Self.makeStore(api)
        store.query = "schulter"
        let running = store.task
        await api.sent(1)
        store.clearOnLogout()
        await api.answer(0, succeeds ? .success(Self.answer("Schulter")) : .failure(HLError.server(status: 403, code: nil, message: "")))
        await running?.value
        #expect(store.query.isEmpty)
        #expect(store.phase == .idle)
        #expect(store.answered == nil)
        #expect(!store.isRefused)
    }

    @Test("an older word's answer never stands under the newer word, whichever comes first", arguments: [true, false])
    func overtaken(succeeds: Bool) async {
        let api = HeldSearchAPI()
        let store = Self.makeStore(api)
        let late: Result<RecordSearchAnswer, any Error> = succeeds ? .success(Self.answer("Knie")) : .failure(Self.failure)
        // The older answer comes first.
        store.query = "knie"
        let first = store.task
        await api.sent(1)
        store.query = "schulter"
        let second = store.task
        await api.sent(2)
        await api.answer(0, late)
        await first?.value
        #expect(store.phase == .searching)
        await api.answer(1, .success(Self.answer("Schulter")))
        await second?.value
        #expect(store.phase == .loaded(Self.answer("Schulter")))
        // The older answer comes last.
        store.query = "knie links"
        let third = store.task
        await api.sent(3)
        store.query = "hand"
        let fourth = store.task
        await api.sent(4)
        await api.answer(3, .success(Self.answer("Hand")))
        await fourth?.value
        await api.answer(2, late)
        await third?.value
        #expect(store.phase == .loaded(Self.answer("Hand")))
        #expect(!store.showsEarlierWord)
    }

    // MARK: - What stands meanwhile

    @Test("the hits of the word before stand in as such, and go when the answer takes too long")
    func standsInForAMoment() async {
        let api = HeldSearchAPI()
        let waits = HeldWaits(holding: [Self.standIn])
        let store = await Self.answeredKnee(api, waits: waits, more: true)
        #expect(!store.showsEarlierWord)
        store.query = "schulter"
        let running = store.task
        await api.sent(2)
        await waits.begun(Self.standIn)
        #expect(store.phase == .loaded(Self.answer("Knie", more: true)))
        #expect(store.showsEarlierWord)
        // No further hits for a word that is no longer asked.
        store.showMore(of: Self.answer("Knie", more: true).groups[0])
        #expect(store.expanded.isEmpty)

        await waits.end(Self.standIn)
        await store.standInTask?.value
        #expect(store.phase == .searching)
        await api.answer(1, .success(Self.answer("Schulter")))
        await running?.value
        #expect(store.phase == .loaded(Self.answer("Schulter")))
        #expect(!store.showsEarlierWord)
    }

    @Test("\"No matches\" does not outlive its word")
    func emptyAnswerGoesAtOnce() async {
        let api = HeldSearchAPI()
        let store = Self.makeStore(api)
        store.query = "knie"
        let first = store.task
        await api.sent(1)
        await api.answer(0, .success(RecordSearchAnswer(groups: [])))
        await first?.value
        #expect(store.phase == .loaded(RecordSearchAnswer(groups: [])))
        store.query = "schulter"
        #expect(store.phase == .searching)
        let second = store.task
        await api.sent(2)
        await api.answer(1, .success(Self.answer("Schulter")))
        await second?.value
    }

    @Test("a search the server holds back shows neither the hits before nor \"No matches\", and goes on by itself")
    func heldBackByTheServer() async {
        let api = HeldSearchAPI()
        let waits = HeldWaits(holding: [Self.standIn, .seconds(40)])
        let store = await Self.answeredKnee(api, waits: waits)
        store.query = "schulter"
        let running = store.task
        await api.sent(2)
        await waits.begun(Self.standIn)
        #expect(store.showsEarlierWord)
        await api.answer(1, .failure(HLError.rateLimited(retryAfter: 40)))
        await waits.begun(.seconds(40))
        #expect(store.phase == .waiting)
        #expect(!store.isRefreshing)

        await waits.end(.seconds(40))
        await api.sent(3)
        await api.answer(2, .success(Self.answer("Schulter")))
        await running?.value
        #expect(store.phase == .loaded(Self.answer("Schulter")))
        // The stand-in's time runs out later and takes nothing away.
        let standIn = store.standInTask
        await waits.end(Self.standIn)
        await standIn?.value
        #expect(store.phase == .loaded(Self.answer("Schulter")))
    }

    @Test("further hits that are held back leave the first ones on screen")
    func moreHeldBack() async {
        let api = HeldSearchAPI()
        let waits = HeldWaits(holding: [.seconds(40)])
        let store = await Self.answeredKnee(api, waits: waits, more: true)
        let knee = Self.answer("Knie", more: true)
        store.showMore(of: knee.groups[0])
        let running = store.task
        await api.sent(2)
        await api.answer(1, .failure(HLError.rateLimited(retryAfter: 40)))
        await waits.begun(.seconds(40))
        #expect(store.phase == .loaded(knee))
        #expect(store.isLoadingMore(of: knee.groups[0]))
        await waits.end(.seconds(40))
        await api.sent(3)
        await api.answer(2, .success(knee))
        await running?.value
        #expect(!store.isLoadingMore(of: knee.groups[0]))
    }

    // MARK: - Shared records

    @Test("a workout is offered in the person's own record only", arguments: [true, false])
    func workoutsInASharedRecord(isShared: Bool) async throws {
        let api = HeldSearchAPI()
        let store = try Self.makeStore(api, sharedRecord: isShared ? RecordSearchTests.sharedRecord("null") : nil)
        let run = RecordSearchHit(id: "workout:w1", kind: .workout, title: nil, path: "/insights/workouts/w1")
        store.query = "knie"
        let running = store.task
        await api.sent(1)
        await api.answer(0, .success(RecordSearchAnswer(
            groups: [RecordSearchGroup(kind: .workout, hits: [run])] + Self.answer("Knie").groups
        )))
        await running?.value
        guard case let .loaded(answer) = store.phase else {
            Issue.record("no answer: \(store.phase)")
            return
        }
        #expect(answer.groups.map(\.kind) == (isShared ? [.visit] : [.workout, .visit]))
        // The page is left out because its route takes no record.
        #expect(APIClient.recordRoute(for: "/api/workouts/w1") == .actor)
    }
}
