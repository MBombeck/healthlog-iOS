import Foundation
@testable import HealthLog
import Synchronization
import Testing

/// A meal this app deleted comes back when Apple Health shows it again; one the
/// person deleted in HealthLog never does (server 1.51.0,
/// `nutrition.meal-source-deletions`).
@Suite("Meals that come back to Apple Health")
struct MealReturnTests {
    typealias Fixture = NutritionMealSyncTests

    /// The server's memory of meals: a deletion by the source can be undone by
    /// the source, a deletion in HealthLog cannot.
    private final class Server: NutritionMealUploading, Sendable {
        enum Meal: Equatable { case there, deletedBySource, deletedInHealthLog }

        struct State {
            var meals: [String: Meal] = [:]
            var calls: [MealBatchRequest] = []
            var reopens = true
        }

        let state = Mutex(State())

        var calls: [MealBatchRequest] {
            state.withLock { $0.calls }
        }

        func meal(_ id: String) -> Meal? {
            state.withLock { $0.meals[id] }
        }

        func deleteInHealthLog(_ id: String) {
            state.withLock { $0.meals[id] = .deletedInHealthLog }
        }

        func upload(_ body: Data) async throws -> MealBatchResponse {
            let request = try JSONDecoder().decode(MealBatchRequest.self, from: body)
            return state.withLock { state in
                state.calls.append(request)
                let deletes = request.deletes.enumerated().map { index, id in
                    let held = state.meals[id] == .there
                    if held { state.meals[id] = .deletedBySource }
                    return MealBatchResponse.DeleteResult(index: index, status: held ? "deleted" : "not_found")
                }
                let meals = request.meals.enumerated().map { index, meal in
                    let old = state.meals[meal.externalId]
                    if old == .deletedInHealthLog || (old == .deletedBySource && !state.reopens) {
                        return MealBatchResponse.MealResult(index: index, status: "skipped", id: nil, reason: "deleted")
                    }
                    state.meals[meal.externalId] = .there
                    return .init(index: index, status: old == nil ? "inserted" : "updated", id: "cm\(index)", reason: nil)
                }
                return MealBatchResponse(meals: meals, deletes: deletes)
            }
        }
    }

    private struct Phone {
        let reader = MealFakeReader()
        let ledger = DayTotalLedger.onDevice()
        let server = Server()
        let defaults = Fixture.defaults()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("meals-\(UUID().uuidString)")

        @discardableResult
        func pass(now: Date = Fixture.noon.addingTimeInterval(3600)) async -> NutritionMealPassResult {
            await NutritionMealImporter(
                reader: reader,
                uploader: server,
                cursors: NutritionMealCursorStore(defaults: defaults),
                looseIndexes: LooseMealIndexStore(directory: directory),
                ledger: ledger,
                isEnabled: { true },
                serverReopens: { [server] in server.state.withLock { $0.reopens } },
                serverKeepsStates: { false },
                owner: { "owner-a" },
                now: { now }
            ).sync()
        }

        var cursor: NutritionMealCursor {
            NutritionMealCursorStore(defaults: defaults).load(owner: "owner-a")
        }

        /// Runs a pass and answers how many calls it made.
        func calls(now: Date = Fixture.noon.addingTimeInterval(3600)) async -> Int {
            let before = server.calls.count
            await pass(now: now)
            return server.calls.count - before
        }
    }

    @Test("a loose meal deleted and readable again goes out once, without a new sample")
    func looseMealReturns() async {
        let phone = Phone()
        let energy = Fixture.sample(.energy, 400)
        let id = LooseMealKey(energy).externalId
        await phone.reader.addLoose([energy])
        await phone.pass()
        await phone.reader.deleteLoose(energy.id)
        await phone.pass()
        #expect(phone.server.meal(id) == .deletedBySource)
        #expect(await phone.calls() == 0, "gone here, nothing to say")

        await phone.reader.restoreLoose(energy)
        #expect(await phone.calls() == 1)
        #expect(phone.server.meal(id) == .there)
        #expect(await phone.calls() == 0, "once")
        #expect(phone.cursor.sourceDeletions == nil)
    }

    @Test("a food correlation returns the same way")
    func correlationReturns() async {
        let phone = Phone()
        let meal = Fixture.correlation([Fixture.sample(.energy, 500)])
        await phone.reader.addCorrelation(meal)
        await phone.pass()
        await phone.reader.deleteCorrelation(meal.id)
        await phone.pass()
        #expect(phone.server.meal(meal.id.uuidString) == .deletedBySource)
        await phone.reader.restoreCorrelation(meal)
        #expect(await phone.calls() == 1)
        #expect(phone.server.meal(meal.id.uuidString) == .there)
        #expect(await phone.calls() == 0)
    }

    @Test("a meal deleted in HealthLog stays away: asked at most once, then forgotten")
    func deletedInHealthLog() async {
        let phone = Phone()
        let energy = Fixture.sample(.energy, 400)
        let id = LooseMealKey(energy).externalId
        await phone.reader.addLoose([energy])
        await phone.pass()

        // The person deletes it, then Apple Health loses it as well.
        phone.server.deleteInHealthLog(id)
        await phone.reader.deleteLoose(energy.id)
        await phone.pass()
        #expect(phone.cursor.sourceDeletions == nil, "the server did not hold it, so it was not this app that deleted it")
        await phone.reader.restoreLoose(energy)
        #expect(await phone.calls() == 0)

        // The other order: deleted by the source, back, then by the person.
        let other = Fixture.sample(.protein, 30, food: "Shake")
        let otherID = LooseMealKey(other).externalId
        await phone.reader.addLoose([other])
        await phone.pass()
        await phone.reader.deleteLoose(other.id)
        await phone.pass()
        phone.server.deleteInHealthLog(otherID)
        await phone.reader.restoreLoose(other)
        #expect(await phone.calls() == 1)
        #expect(phone.server.meal(otherID) == .deletedInHealthLog)
        #expect(await phone.calls() == 0, "the refusal is final")
    }

    @Test("a deletion is remembered for a while, not forever")
    func horizon() async {
        let phone = Phone()
        let meal = Fixture.correlation([Fixture.sample(.energy, 500)])
        await phone.reader.addCorrelation(meal)
        await phone.pass()
        await phone.reader.deleteCorrelation(meal.id)
        await phone.pass()
        // Another deletion long after prunes the first note.
        let late = Fixture.noon.addingTimeInterval(NutritionMealReturns.horizon + 7200)
        let second = Fixture.correlation([Fixture.sample(.energy, 1, at: late)], at: late)
        await phone.reader.addCorrelation(second)
        await phone.pass(now: late)
        await phone.reader.restoreCorrelation(meal)
        #expect(await phone.calls(now: late) == 0)
        #expect(phone.server.meal(meal.id.uuidString) == .deletedBySource)
    }

    @Test("an older server is not asked; the meal comes back once it can")
    func olderServer() async {
        let phone = Phone()
        phone.server.state.withLock { $0.reopens = false }
        let energy = Fixture.sample(.energy, 400)
        await phone.reader.addLoose([energy])
        await phone.pass()
        await phone.reader.deleteLoose(energy.id)
        await phone.pass()
        await phone.reader.restoreLoose(energy)
        #expect(await phone.calls() == 0)
        phone.server.state.withLock { $0.reopens = true }
        #expect(await phone.calls() == 1)
        #expect(phone.server.meal(LooseMealKey(energy).externalId) == .there)
    }

    /// The server replaces a meal whole, so a part would take the place of the
    /// full meal another phone sent, and nothing says it is only a part.
    @Test("an update sends no meal again, not even one Apple Health shows in part", arguments: [true, false])
    func updateSendsNothing(serverReopens: Bool) async throws {
        let phone = Phone()
        phone.server.state.withLock { $0.reopens = serverReopens }
        let energy = Fixture.sample(.energy, 400)
        let id = LooseMealKey(energy).externalId
        await phone.reader.addLoose([energy, Fixture.sample(.protein, 25)])
        await phone.pass()
        // What 1.7.3 leaves: the cursor without a field of this build and, after
        // a backup or a false deletion, no index entry for the meal.
        let old = try #require(phone.defaults.data(forKey: NutritionMealCursorStore.key(owner: "owner-a")))
        let fields = try #require(JSONSerialization.jsonObject(with: old) as? [String: Any]).keys
        #expect(!fields.contains("sourceDeletions"))
        LooseMealIndexStore(directory: phone.directory).clear(owner: "owner-a")
        await phone.reader.withdraw([.protein])
        #expect(await phone.calls() == 0)
        #expect(await phone.calls() == 0)
        #expect(phone.server.meal(id) == .there)
    }

    @Test("a meal whose other samples were only hidden comes back whole or not at all")
    func returnsWhole() async {
        let phone = Phone()
        let energy = Fixture.sample(.energy, 400)
        let id = LooseMealKey(energy).externalId
        let others = [Fixture.sample(.protein, 25), Fixture.sample(.fat, 12)]
        await phone.reader.addLoose([energy] + others)
        await phone.pass()
        // One sample is really deleted; the permission goes at the same time.
        await phone.reader.deleteLoose(energy.id)
        await phone.reader.withdraw(Set(NutrientCode.allCases))
        await phone.pass()
        #expect(phone.server.meal(id) == .deletedBySource)

        await phone.reader.withdraw([.fat])
        #expect(await phone.calls() == 0, "one of the two is still missing")
        #expect(phone.cursor.sourceDeletions?.count == 1)
        await phone.reader.withdraw([])
        #expect(await phone.calls() == 1)
        #expect(phone.server.calls.last?.meals.first?.nutrients.keys.sorted() == ["fat", "protein"])
        #expect(await phone.calls() == 0)
    }

    @Test("meals weeks apart are read apart")
    func runs() {
        let day = 24.0 * 3600
        let keys = [0, 3600, day * 10, day * 10 + 60].map {
            LooseMealKey(Fixture.sample(.energy, 1, at: Fixture.noon.addingTimeInterval($0)))
        }
        #expect(NutritionMealReturns.runs(Set(keys)).map(\.count) == [2, 2])
        #expect(NutritionMealReturns.runs([]).isEmpty)
    }
}
