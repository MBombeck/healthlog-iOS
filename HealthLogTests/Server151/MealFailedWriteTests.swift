import Foundation
@testable import HealthLog
import Synchronization
import Testing

/// A call of which the server stored nothing (1.51.0: a failed write takes the
/// whole call with it).
@Suite("Meals: a call the server could not write")
struct MealFailedWriteTests {
    typealias Fixture = NutritionMealSyncTests

    private static func meals(_ count: Int) -> [FoodCorrelationRecord] {
        (0 ..< count).map { Fixture.correlation([Fixture.sample(.energy, Double($0 + 1))]) }
    }

    @Test("every meal goes out again, none is ticked off, and the anchor waits")
    func wholeCallFails() async {
        let phone = MealPhone(server: MealStateServer())
        let meals = Self.meals(6)
        for meal in meals {
            await phone.reader.addCorrelation(meal)
        }
        let loose = Fixture.sample(.protein, 20)
        await phone.reader.addLoose([loose])
        phone.server.set { $0.cannotWrite = true }
        guard case let .held(outcome) = await phone.pass() else {
            Issue.record("the pass did not hold")
            return
        }
        #expect(outcome.settled == 0)
        #expect(phone.cursor.correlationAnchor == nil && phone.cursor.looseAnchor == nil)

        phone.server.set { $0.cannotWrite = false }
        await phone.pass()
        for id in meals.map(\.id.uuidString) + [LooseMealKey(loose).externalId] {
            #expect(phone.server.meal(id) != nil)
        }
        #expect(phone.cursor.correlationAnchor != nil && phone.cursor.looseAnchor != nil && phone.cursor.resend.isEmpty)
        #expect(await phone.calls() == 0)
    }

    @Test("a server that never writes again gets a few calls per pass, and no meal is lost")
    func noEndlessLoop() async {
        let phone = MealPhone(server: MealStateServer())
        let meals = Self.meals(6)
        for meal in meals {
            await phone.reader.addCorrelation(meal)
        }
        phone.server.set { $0.cannotWrite = true }
        for _ in 0 ..< 12 {
            await phone.pass()
        }
        #expect(phone.server.calls < 60, "a few per pass, a closer look every fifth")
        #expect(Set(phone.cursor.resend) == Set(meals.map(\.id.uuidString)), "owed, once the page is taken after five passes")
        phone.server.set { $0.cannotWrite = false }
        await phone.pass()
        #expect(meals.allSatisfy { phone.server.meal($0.id.uuidString) != nil })
        #expect(phone.cursor.resend.isEmpty)
    }

    @Test("one meal the server cannot write costs only itself")
    func onePoisonedMeal() async {
        let phone = MealPhone(server: MealStateServer())
        let meals = Self.meals(200)
        for meal in meals {
            await phone.reader.addCorrelation(meal)
        }
        let bad = meals[77].id.uuidString
        phone.server.set { $0.poison = [bad] }
        #expect(await phone.calls() < 20)
        #expect(meals.count { phone.server.meal($0.id.uuidString) != nil } == 199)
        #expect(phone.cursor.resend == [bad])
        #expect(phone.cursor.correlationAnchor != nil)

        // Alone in its page as well: later meals still arrive.
        let later = Fixture.correlation([Fixture.sample(.energy, 7)])
        await phone.reader.addCorrelation(later)
        await phone.pass()
        #expect(phone.server.meal(later.id.uuidString) != nil)
        #expect(await phone.calls() == 1, "the owed one, once a pass")
    }

    @Test("two meals the server never takes, far apart, do not keep the others")
    func twoPoisonedMeals() async {
        let phone = MealPhone(server: MealStateServer())
        let meals = Self.meals(200)
        for meal in meals {
            await phone.reader.addCorrelation(meal)
        }
        let bad = Set([20, 170].map { meals[$0].id.uuidString })
        phone.server.set { $0.poison = bad }
        for _ in 0 ..< 12 {
            await phone.pass()
        }
        #expect(meals.count { phone.server.meal($0.id.uuidString) != nil } == 198)
        #expect(Set(phone.cursor.resend) == bad)
        #expect(phone.server.calls < 100)
    }

    @Test("the closer look has a limit of calls")
    func closerLookIsBounded() async {
        let phone = MealPhone(server: MealStateServer())
        for meal in Self.meals(500) {
            await phone.reader.addCorrelation(meal)
        }
        phone.server.set { $0.cannotWrite = true }
        for _ in 0 ..< 15 {
            #expect(await phone.calls() <= NutritionMealImporter.maxSplitCalls + 6)
        }
    }

    @Test("an owed correlation stays owed while it cannot be read, until its deletion is reported")
    func owedCorrelation() async {
        let phone = MealPhone(server: MealStateServer())
        let good = Fixture.correlation([Fixture.sample(.energy, 1)])
        let bad = Fixture.correlation([Fixture.sample(.energy, 2)])
        await phone.reader.addCorrelation(good)
        await phone.reader.addCorrelation(bad)
        phone.server.set { $0.poison = [bad.id.uuidString] }
        await phone.pass()
        #expect(phone.cursor.resend == [bad.id.uuidString])
        await phone.reader.hideCorrelation(bad.id)
        await phone.pass()
        #expect(phone.cursor.resend == [bad.id.uuidString])
        await phone.reader.deleteCorrelation(bad.id)
        await phone.pass()
        #expect(phone.cursor.resend.isEmpty)
    }

    @Test("deletions of a held page are still known as this app's own")
    func deletionInHeldPage() async {
        let phone = MealPhone(server: MealStateServer())
        let old = Fixture.correlation([Fixture.sample(.energy, 1)])
        await phone.reader.addCorrelation(old)
        await phone.pass()
        await phone.reader.deleteCorrelation(old.id)
        await phone.reader.addCorrelation(Self.meals(1)[0])
        phone.server.set { $0.cannotWrite = true }
        await phone.pass()
        phone.server.set { $0.cannotWrite = false }
        await phone.pass()
        await phone.reader.restoreCorrelation(old)
        await phone.pass()
        #expect(phone.server.meal(old.id.uuidString) != nil)
    }
}
