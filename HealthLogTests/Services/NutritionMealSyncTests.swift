import CryptoKit
import Foundation
@testable import HealthLog
import Testing

/// Meals from Apple Health (server 1.50.0, contract #208).
@Suite("Meals from Apple Health: mapping, grouping, batching, answers, cursor")
struct NutritionMealSyncTests {
    // MARK: - Fixtures

    static let noon = Date(timeIntervalSince1970: 1_796_128_260) // 2026-12-01T12:31:00Z

    static func defaults(meals: Bool = true) -> UserDefaults {
        let name = "NutritionMealSyncTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name) ?? .standard
        defaults.removePersistentDomain(forName: name)
        defaults.set(meals ? ["nutrition.meals"] : ["measurement.reading-timezone"], forKey: KnownServerVersion.capabilitiesDefaultsKey)
        return defaults
    }

    static func sample(
        _ code: NutrientCode,
        _ amount: Double,
        at start: Date = noon,
        end: Date? = nil,
        bundle: String = "com.cronometer.ios",
        food: String? = nil,
        meal: String? = nil
    ) -> DietaryMealSample {
        DietaryMealSample(
            id: UUID(),
            code: code,
            amount: amount,
            start: start,
            end: end ?? start,
            sourceBundle: bundle,
            foodType: food,
            mealType: meal
        )
    }

    static func correlation(
        _ members: [DietaryMealSample],
        at start: Date = noon,
        end: Date? = nil,
        food: String? = "Chicken salad",
        meal: String? = nil
    ) -> FoodCorrelationRecord {
        FoodCorrelationRecord(id: UUID(), start: start, end: end ?? start, foodType: food, mealType: meal, members: members)
    }

    static func answer(_ batch: MealBatchRequest, meal status: (Int) -> (String, String?) = { _ in
        ("inserted", nil)
    }) -> MealBatchResponse {
        MealBatchResponse(
            meals: batch.meals.indices.map { index in
                let (state, reason) = status(index)
                return .init(index: index, status: state, id: state == "skipped" ? nil : "cm\(index)", reason: reason)
            },
            deletes: batch.deletes.indices.map { .init(index: $0, status: "deleted") }
        )
    }

    static func importer(
        reader: MealFakeReader,
        uploader: MealFakeUploader,
        defaults: UserDefaults,
        directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("meals-\(UUID().uuidString)"),
        enabled: Bool = true,
        owner: String? = "owner-a",
        now: Date = noon.addingTimeInterval(3600)
    ) -> NutritionMealImporter {
        let open = enabled && NutritionMealsGate.serverTakesMeals(defaults: defaults)
        return NutritionMealImporter(
            reader: reader,
            uploader: uploader,
            cursors: NutritionMealCursorStore(defaults: defaults),
            looseIndexes: LooseMealIndexStore(directory: directory),
            ledger: .onDevice(),
            isEnabled: { open },
            serverReopens: { false },
            serverKeepsStates: { false },
            owner: { owner },
            now: { now }
        )
    }

    // MARK: - Gate

    @Test("meals sync only against a server that lists nutrition.meals")
    func gate() async {
        #expect(NutritionMealsGate.serverTakesMeals(defaults: Self.defaults()))
        #expect(!NutritionMealsGate.serverTakesMeals(defaults: Self.defaults(meals: false)))

        let reader = MealFakeReader()
        await reader.addCorrelation(Self.correlation([Self.sample(.energy, 500)]))
        let uploader = MealFakeUploader { Self.answer($0) }
        let closed = Self.importer(reader: reader, uploader: uploader, defaults: Self.defaults(meals: false))
        #expect(await closed.sync() == .off)
        #expect(await reader.reads == 0, "a closed gate reads nothing from Apple Health")
        #expect(await uploader.calls.isEmpty)

        let signedOut = Self.importer(reader: reader, uploader: uploader, defaults: Self.defaults(), owner: nil)
        #expect(await signedOut.sync() == .off)
        #expect(await uploader.calls.isEmpty)
    }

    // MARK: - Mapping

    @Test("a food correlation becomes one meal with the contract's fields")
    func correlationMapping() throws {
        let members = [
            Self.sample(.energy, 300), Self.sample(.energy, 220.5),
            Self.sample(.protein, 32.5), Self.sample(.carbohydrates, 41), Self.sample(.fat, 22),
            Self.sample(.sodium, 870), Self.sample(.vitaminD, 2.5), Self.sample(.water, 150)
        ]
        let record = Self.correlation(members, end: Self.noon.addingTimeInterval(900), food: "  Chicken salad  ", meal: "Lunch")
        let meal = try #require(NutritionMealMapping.meal(from: record))
        #expect(meal.externalId == record.id.uuidString)
        #expect(meal.occurredAt == "2026-12-01T12:31:00.000Z")
        #expect(meal.endedAt == "2026-12-01T12:46:00.000Z")
        #expect(meal.name == "Chicken salad")
        #expect(meal.mealType == "lunch")
        #expect(meal.nutrients["energy"] == MealNutrientAmount(amount: 520.5, unit: "kcal"))
        #expect(meal.nutrients["protein"] == MealNutrientAmount(amount: 32.5, unit: "g"))
        #expect(meal.nutrients["carbohydrates"] == MealNutrientAmount(amount: 41, unit: "g"))
        #expect(meal.nutrients["fat"] == MealNutrientAmount(amount: 22, unit: "g"))
        #expect(meal.nutrients["sodium"] == MealNutrientAmount(amount: 870, unit: "mg"))
        #expect(meal.nutrients["vitamin_d"] == MealNutrientAmount(amount: 2.5, unit: "ug"))
        #expect(meal.nutrients["water"] == MealNutrientAmount(amount: 150, unit: "ml"))
        #expect(meal.nutrients.count == 7)

        let json = try #require(
            JSONSerialization.jsonObject(with: NutritionMealBatching.body(for: [.meal(meal)])) as? [String: Any]
        )
        #expect(Set(json.keys) == ["meals", "deletes"], "both arrays, never a source field")
        let wire = try #require((json["meals"] as? [[String: Any]])?.first)
        #expect(Set(wire.keys) == ["externalId", "occurredAt", "endedAt", "name", "mealType", "nutrients"])
        #expect((wire["nutrients"] as? [String: [String: Any]])?["energy"]?["unit"] as? String == "kcal")
    }

    @Test("the units are the day-total batch's, for every code a meal can carry")
    func unitsMatchTheDayTotals() {
        for item in NutrientCatalog.syncItems(includingMacros: true) {
            #expect(NutritionMealMapping.unitByCode[item.code] == item.unit, "\(item.code.rawValue)")
        }
        #expect(NutritionMealMapping.unitByCode.count == NutrientCatalog.syncItems(includingMacros: true).count)
        #expect(Set(NutritionMealMapping.unitByCode.values).isSubset(of: ["kcal", "g", "mg", "ug", "ml"]))
    }

    @Test("an equal end is null, no meal word is unknown, a long name is cut to 200")
    func optionalFields() throws {
        let long = String(repeating: "a", count: 260)
        let meal = try #require(NutritionMealMapping.meal(from: Self.correlation([Self.sample(.energy, 10)], food: long)))
        #expect(meal.endedAt == nil)
        #expect(meal.mealType == "unknown")
        #expect(meal.name?.count == 200)
        #expect(NutritionMealMapping.mealType("Frühstück") == "breakfast")
        #expect(NutritionMealMapping.mealType("DINNER") == "dinner")
        #expect(NutritionMealMapping.mealType("Snacks") == "snack")
        #expect(NutritionMealMapping.mealType("Brunch") == "unknown")
        // A member's meal word counts when the correlation has none.
        let fromMember = NutritionMealMapping.meal(from: Self.correlation([Self.sample(.energy, 10, meal: "breakfast")]))
        #expect(fromMember?.mealType == "breakfast")
    }

    @Test("a correlation with nothing readable and no name is not sent")
    func emptyCorrelation() {
        #expect(NutritionMealMapping.meal(from: Self.correlation([], food: nil)) == nil)
        #expect(NutritionMealMapping.meal(from: Self.correlation([], food: "Apple"))?.nutrients.isEmpty == true)
    }

    // MARK: - Loose samples

    @Test("loose samples group by source, start, end and food name")
    func looseGrouping() throws {
        let later = Self.noon.addingTimeInterval(60)
        let samples = [
            Self.sample(.energy, 200), Self.sample(.protein, 10), Self.sample(.energy, 100),
            Self.sample(.energy, 50, bundle: "com.other"),
            Self.sample(.energy, 80, at: later),
            Self.sample(.energy, 70, food: "Oats")
        ]
        let groups = NutritionMealGrouping.groups(samples)
        #expect(groups.count == 4)
        let key = LooseMealKey(sourceBundle: "com.cronometer.ios", start: Self.noon, end: Self.noon, foodType: nil)
        let meal = try #require(NutritionMealGrouping.meal(key: key, samples: groups[key] ?? []))
        #expect(meal.nutrients["energy"]?.amount == 300)
        #expect(meal.nutrients["protein"]?.amount == 10)
        #expect(meal.name == nil)
        #expect(meal.mealType == "unknown")
    }

    @Test("the loose externalId is hkg: plus the SHA-256 of bundle|start|end|food, stable")
    func looseExternalID() {
        let key = LooseMealKey(sourceBundle: "com.cronometer.ios", start: Self.noon, end: Self.noon, foodType: " Oats ")
        let raw = "com.cronometer.ios|2026-12-01T12:31:00.000Z|2026-12-01T12:31:00.000Z|Oats"
        let hex = SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
        #expect(key.externalId == "hkg:" + hex)
        #expect(key.externalId.count == 68)
        #expect(LooseMealKey(sourceBundle: "com.cronometer.ios", start: Self.noon, end: Self.noon, foodType: "Oats") == key)
        let unnamed = LooseMealKey(sourceBundle: "com.cronometer.ios", start: Self.noon, end: Self.noon, foodType: "")
        #expect(unnamed.foodType == nil)
        #expect(unnamed.externalId.hasSuffix(
            SHA256.hash(data: Data("com.cronometer.ios|2026-12-01T12:31:00.000Z|2026-12-01T12:31:00.000Z|".utf8))
                .map { String(format: "%02x", $0) }.joined()
        ))
    }

    @Test("a lone water or caffeine sample is no meal unless it has a name")
    func drinksAreNoMeal() {
        let key = LooseMealKey(sourceBundle: "com.water", start: Self.noon, end: Self.noon, foodType: nil)
        #expect(NutritionMealGrouping.meal(key: key, samples: [Self.sample(.water, 250, bundle: "com.water")]) == nil)
        #expect(NutritionMealGrouping.meal(key: key, samples: [Self.sample(.caffeine, 80, bundle: "com.water")]) == nil)
        let named = LooseMealKey(sourceBundle: "com.water", start: Self.noon, end: Self.noon, foodType: "Espresso")
        #expect(NutritionMealGrouping.meal(key: named, samples: [Self.sample(.caffeine, 80, bundle: "com.water")]) != nil)
    }

    @Test("the index finds a meal from one deleted sample UUID and survives a round trip")
    func looseIndex() throws {
        var index = LooseMealIndex()
        let key = LooseMealKey(sourceBundle: "a", start: Self.noon, end: Self.noon, foodType: nil)
        let ids = [UUID(), UUID(), UUID()]
        index.remember(key, members: ids)
        #expect(Set(index.entries[key.externalId]?.memberIDs ?? []) == Set(ids))
        #expect(index.keys(holding: [ids[1]]) == [key])
        #expect(index.keys(holding: [UUID()]).isEmpty)
        let decoded = try JSONDecoder().decode(LooseMealIndex.self, from: JSONEncoder().encode(index))
        #expect(decoded == index)
        index.prune(now: Self.noon.addingTimeInterval(LooseMealIndex.horizon + 1))
        #expect(index.entries.isEmpty)
    }

    // MARK: - Batching and answers

    @Test("at most 500 items per call, meals and deletes together")
    func batchLimit() {
        let items: [MealBatchItem] = (0 ..< 1100).map { .delete("id-\($0)") }
            + (0 ..< 100).compactMap { _ in NutritionMealMapping.meal(from: Self.correlation([Self.sample(.energy, 1)])) }
            .map(MealBatchItem.meal)
        let batches = NutritionMealBatching.batches(items)
        #expect(batches.map(\.count) == [500, 500, 200])
        let last = NutritionMealBatching.request(for: batches[2])
        #expect(last.deletes.count == 100)
        #expect(last.meals.count == 100)
    }

    @Test("upsert_failed and unanswered meals go out again, every other skip is final")
    func classify() throws {
        let meals = try (0 ..< 6).map { _ in
            try #require(NutritionMealMapping.meal(from: Self.correlation([Self.sample(.energy, 1)])))
        }
        let batch = meals.map(MealBatchItem.meal) + [.delete("gone-1"), .delete("gone-2")]
        let response = MealBatchResponse(
            meals: [
                .init(index: 0, status: "inserted", id: "a", reason: nil),
                .init(index: 1, status: "updated", id: "b", reason: nil),
                .init(index: 2, status: "unchanged", id: "c", reason: nil),
                .init(index: 3, status: "skipped", id: nil, reason: "upsert_failed"),
                .init(index: 4, status: "skipped", id: nil, reason: "deleted")
                // index 5 unanswered
            ],
            deletes: [.init(index: 0, status: "not_found")]
        )
        let outcome = MealBatchOutcome.classify(response, batch: batch)
        #expect(outcome.inserted == 1)
        #expect(outcome.updated == 1)
        #expect(outcome.unchanged == 1)
        #expect(outcome.skipped == 1)
        #expect(outcome.resend == [meals[3].externalId, meals[5].externalId], "skipped deleted is final, never resent")
        #expect(outcome.deleted == 1)
        #expect(outcome.pendingDeletes == ["gone-2"])
    }
}

/// The importer's passes over the in-memory Apple Health below.
@Suite("Meals from Apple Health: the pass")
struct NutritionMealPassTests {
    typealias Fixture = NutritionMealSyncTests

    // MARK: - The pass

    @Test("a pass sends correlations, moves the anchor, and resends upsert_failed first next time")
    func resendFlow() async {
        let defaults = Fixture.defaults()
        let reader = MealFakeReader()
        let first = Fixture.correlation([Fixture.sample(.energy, 500)])
        let second = Fixture.correlation([Fixture.sample(.protein, 20)], food: "Shake")
        await reader.addCorrelation(first)
        await reader.addCorrelation(second)
        let failSecond = MealFakeUploader { request in
            Fixture
                .answer(request) { request.meals[$0].externalId == second.id.uuidString ? ("skipped", "upsert_failed") : ("inserted", nil) }
        }
        let importer = Fixture.importer(reader: reader, uploader: failSecond, defaults: defaults)
        guard case let .completed(outcome) = await importer.sync() else {
            Issue.record("the pass did not complete")
            return
        }
        #expect(outcome.inserted == 1)
        let store = NutritionMealCursorStore(defaults: defaults)
        #expect(store.load(owner: "owner-a").resend == [second.id.uuidString])
        #expect(store.load(owner: "owner-a").correlationAnchor != nil)

        let accepting = MealFakeUploader { Fixture.answer($0) }
        _ = await Fixture.importer(reader: reader, uploader: accepting, defaults: defaults).sync()
        let calls = await accepting.calls
        #expect(calls.first?.meals.map(\.externalId) == [second.id.uuidString], "the owed meal goes first and alone")
        #expect(calls.count == 1, "the anchor moved: nothing else is read again")
        #expect(store.load(owner: "owner-a").resend.isEmpty)
    }

    @Test("a deleted correlation goes out as a delete of its UUID")
    func correlationDelete() async {
        let defaults = Fixture.defaults()
        let reader = MealFakeReader()
        let meal = Fixture.correlation([Fixture.sample(.energy, 500)])
        await reader.addCorrelation(meal)
        let uploader = MealFakeUploader { Fixture.answer($0) }
        _ = await Fixture.importer(reader: reader, uploader: uploader, defaults: defaults).sync()
        await reader.deleteCorrelation(meal.id)
        _ = await Fixture.importer(reader: reader, uploader: uploader, defaults: defaults).sync()
        let calls = await uploader.calls
        #expect(calls.count == 2)
        #expect(calls.last?.deletes == [meal.id.uuidString])
        #expect(calls.last?.meals.isEmpty == true)
    }

    @Test("a loose meal is sent once, re-sent when it shrinks, deleted when it empties")
    func looseLifecycle() async {
        let defaults = Fixture.defaults()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("meals-\(UUID().uuidString)")
        let reader = MealFakeReader()
        let energy = Fixture.sample(.energy, 400)
        let protein = Fixture.sample(.protein, 25)
        await reader.addLoose([energy, protein, Fixture.sample(.water, 300, bundle: "com.water")])
        let uploader = MealFakeUploader { Fixture.answer($0) }
        func pass() async -> NutritionMealPassResult {
            await Fixture.importer(reader: reader, uploader: uploader, defaults: defaults, directory: directory).sync()
        }

        _ = await pass()
        var calls = await uploader.calls
        let key = LooseMealKey(energy)
        #expect(calls.count == 1)
        #expect(calls[0].meals.map(\.externalId) == [key.externalId], "the water sample alone is no meal")
        #expect(calls[0].meals.first?.nutrients["energy"]?.amount == 400)

        _ = await pass()
        #expect(await uploader.calls.count == 1, "nothing changed, nothing is sent")

        await reader.deleteLoose(protein.id)
        _ = await pass()
        calls = await uploader.calls
        #expect(calls.count == 2)
        #expect(calls[1].meals.first?.externalId == key.externalId)
        #expect(calls[1].meals.first?.nutrients["protein"] == nil, "the whole meal again, without the deleted sample")
        #expect(calls[1].deletes.isEmpty, "a smaller group is an update under the same id, never delete and create")

        await reader.deleteLoose(energy.id)
        _ = await pass()
        calls = await uploader.calls
        #expect(calls.count == 3)
        #expect(calls[2].deletes == [key.externalId])
        #expect(LooseMealIndexStore(directory: directory).load(owner: "owner-a").entries.isEmpty)
    }

    /// Withdrawing the permission answers like a deletion, and the server never
    /// takes a deleted meal's id again.
    @Test("a withdrawn permission deletes nothing", arguments: [
        Set(NutrientCode.allCases), [.energy, .protein]
    ])
    func withdrawnPermission(nutrients: Set<NutrientCode>) async {
        let defaults = Fixture.defaults()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("meals-\(UUID().uuidString)")
        let reader = MealFakeReader()
        let energy = Fixture.sample(.energy, 400)
        await reader.addLoose([energy, Fixture.sample(.protein, 25), Fixture.sample(.water, 300, bundle: "com.water")])
        let uploader = MealFakeUploader { Fixture.answer($0) }
        func pass() async {
            _ = await Fixture.importer(reader: reader, uploader: uploader, defaults: defaults, directory: directory).sync()
        }
        await pass()
        await reader.withdraw(nutrients)
        await pass()
        #expect(await uploader.calls.count == 1, "nothing is sent for it")
        let key = LooseMealKey(energy)
        #expect(LooseMealIndexStore(directory: directory).load(owner: "owner-a").contains(key))

        await reader.withdraw([])
        let more = Fixture.sample(.fat, 12)
        await reader.addLoose([more])
        await pass()
        let calls = await uploader.calls
        #expect(calls.last?.meals.map(\.externalId) == [key.externalId], "allowed again, the meal goes on")
        #expect(calls.flatMap(\.deletes).isEmpty)
    }

    @Test("a loose meal owed a resend stays owed while it cannot be read")
    func owedMealSurvivesWithdrawal() async {
        let defaults = Fixture.defaults()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("meals-\(UUID().uuidString)")
        let reader = MealFakeReader()
        let energy = Fixture.sample(.energy, 400)
        await reader.addLoose([energy])
        let key = LooseMealKey(energy)
        var cursor = NutritionMealCursor()
        cursor.resend = [key.externalId]
        NutritionMealCursorStore(defaults: defaults).save(cursor, owner: "owner-a")
        var index = LooseMealIndex()
        index.remember(key, members: [energy.id])
        LooseMealIndexStore(directory: directory).save(index, owner: "owner-a")
        await reader.withdraw(Set(NutrientCode.allCases))
        let uploader = MealFakeUploader { Fixture.answer($0) }
        _ = await Fixture.importer(reader: reader, uploader: uploader, defaults: defaults, directory: directory).sync()
        #expect(NutritionMealCursorStore(defaults: defaults).load(owner: "owner-a").resend == [key.externalId])
        #expect(await uploader.calls.allSatisfy(\.deletes.isEmpty))
    }

    @Test("meals recorded before the permission come once it is given")
    func permissionGivenLater() async {
        let defaults = Fixture.defaults()
        let reader = MealFakeReader()
        await reader.addCorrelation(Fixture.correlation([Fixture.sample(.energy, 500)]))
        await reader.withdraw([], correlations: true)
        let uploader = MealFakeUploader { Fixture.answer($0) }
        _ = await Fixture.importer(reader: reader, uploader: uploader, defaults: defaults).sync()
        #expect(await uploader.calls.isEmpty)
        await reader.withdraw([])
        _ = await Fixture.importer(reader: reader, uploader: uploader, defaults: defaults).sync()
        #expect(await uploader.calls.flatMap(\.meals).count == 1)
    }

    @Test("a call without an answer holds the anchor; module.disabled stops the pass")
    func holdAndStop() async {
        let defaults = Fixture.defaults()
        let reader = MealFakeReader()
        await reader.addCorrelation(Fixture.correlation([Fixture.sample(.energy, 500)]))
        let offline = MealFakeUploader { _ in throw HLError.offline }
        guard case .held = await Fixture.importer(reader: reader, uploader: offline, defaults: defaults).sync() else {
            Issue.record("the pass did not hold")
            return
        }
        #expect(NutritionMealCursorStore(defaults: defaults).load(owner: "owner-a").correlationAnchor == nil)

        let disabled = MealFakeUploader { _ in throw HLError.moduleDisabled("nutrients") }
        #expect(await Fixture.importer(reader: reader, uploader: disabled, defaults: defaults).sync() == .off)
        #expect(await disabled.calls.count == 1, "no second call after module.disabled")
    }

    @Test("a refused call is halved until only the bad meal is dropped")
    func refusedIsHalved() async {
        let defaults = Fixture.defaults()
        let reader = MealFakeReader()
        let bad = Fixture.correlation([Fixture.sample(.energy, 1)], food: "bad")
        for index in 0 ..< 4 {
            await reader.addCorrelation(index == 2 ? bad : Fixture.correlation([Fixture.sample(.energy, 1)]))
        }
        let uploader = MealFakeUploader { request in
            if request.meals.contains(where: { $0.name == "bad" }) {
                throw HLError.server(status: 422, code: "nutrition.meals.batch.invalid", message: "")
            }
            return Fixture.answer(request)
        }
        guard case let .completed(outcome) = await Fixture.importer(reader: reader, uploader: uploader, defaults: defaults).sync() else {
            Issue.record("the pass did not complete")
            return
        }
        #expect(outcome.inserted == 3)
        #expect(outcome.skipped == 1)
    }

    @Test("update path: an install that syncs day totals starts meals from an empty cursor and leaves the day totals alone")
    func updatePath() async {
        let defaults = Fixture.defaults()
        let token = HealthKitBackfillWindowStore.partitionToken(for: "owner-a")
        defaults.set(true, forKey: NutrientDailySyncCoordinator.backfillDoneKeyPrefix + token)
        defaults.set(Fixture.noon, forKey: NutrientDailySyncCoordinator.lastSweepEndKeyPrefix + token)
        let reader = MealFakeReader()
        await reader.addLoose([Fixture.sample(.energy, 300, at: Fixture.noon.addingTimeInterval(-40 * 24 * 3600))])
        await reader.addLoose([Fixture.sample(.energy, 200, at: Fixture.noon.addingTimeInterval(-2 * 24 * 3600))])
        let uploader = MealFakeUploader { Fixture.answer($0) }
        _ = await Fixture.importer(reader: reader, uploader: uploader, defaults: defaults).sync()
        let calls = await uploader.calls
        #expect(calls.flatMap(\.meals).count == 1, "loose samples older than 30 days are not read on the first pass")
        let cursor = NutritionMealCursorStore(defaults: defaults).load(owner: "owner-a")
        #expect(cursor.since != nil)
        #expect(defaults.bool(forKey: NutrientDailySyncCoordinator.backfillDoneKeyPrefix + token))
        #expect(defaults.object(forKey: NutrientDailySyncCoordinator.lastSweepEndKeyPrefix + token) as? Date == Fixture.noon)
    }

    @Test("the orchestrator hears succeeded, deferred or disabled")
    func capabilityResult() {
        var outcome = MealBatchOutcome()
        outcome.inserted = 2
        outcome.resend = ["x"]
        #expect(NutritionMealPassResult.off.capabilityResult(.nutritionMeals).disposition == .disabled)
        #expect(NutritionMealPassResult.completed(outcome).capabilityResult(.nutritionMeals).disposition == .succeeded)
        let held = NutritionMealPassResult.held(outcome).capabilityResult(.nutritionMeals)
        #expect(held.disposition == .deferred)
        #expect(held.itemsHeld == 1)
        #expect(HealthSyncCapability.nutritionMeals.requiresExplicitOptIn)
        #expect(HealthSyncCompositionPlan.completeSet.contains(.nutritionMeals))
        #expect(!HealthSyncCompositionPlan.incrementalSet.contains(.nutritionMeals))
    }

    @Test("a sent loose meal that shrinks to water alone stays an update; only an empty group is deleted")
    func shrinkKeepsTheID() async {
        let defaults = Fixture.defaults()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("meals-\(UUID().uuidString)")
        let reader = MealFakeReader()
        let energy = Fixture.sample(.energy, 120)
        let water = Fixture.sample(.water, 200)
        await reader.addLoose([energy, water])
        let uploader = MealFakeUploader { Fixture.answer($0) }
        _ = await Fixture.importer(reader: reader, uploader: uploader, defaults: defaults, directory: directory).sync()
        await reader.deleteLoose(energy.id)
        _ = await Fixture.importer(reader: reader, uploader: uploader, defaults: defaults, directory: directory).sync()
        let calls = await uploader.calls
        let id = LooseMealKey(energy).externalId
        #expect(calls.count == 2)
        #expect(calls[1].deletes.isEmpty)
        #expect(calls[1].meals.map(\.externalId) == [id])
        #expect(calls[1].meals.first?.nutrients == ["water": MealNutrientAmount(amount: 200, unit: "ml")])
    }
}

/// `GET /api/day/{date}` carries `kind: "meal"` events from server 1.50.0
/// (#208). The app reads only the `movement` block of the day; a new
/// event kind must never cost that read.
@Suite("Day read: unknown event kinds")
struct DayEventKindToleranceTests {
    @Test("a day with meal events and an unknown kind still decodes its movement")
    func mealEventsAreSkipped() throws {
        let json = #"""
        {"date":"2026-12-01","movement":{"distance":{"unit":"km","total":4.2}},
         "events":[{"kind":"meal","id":"cm4","at":"2026-12-01T12:31:00.000Z","name":"Chicken salad","mealType":"lunch"},
                   {"kind":"something-new","payload":{"x":[1,2,3]}}]}
        """#
        let day = try JSONDecoder.hlDefault.decode(DayMovementPayload.self, from: Data(json.utf8))
        #expect(day.blockPresent)
        #expect(day.movement?.distance?.total == 4.2)
        let plain = try JSONDecoder.hlDefault.decode(
            DayMovementPayload.self,
            from: Data(#"{"date":"2026-12-01","movement":{"distance":{"unit":"km","total":4.2}}}"#.utf8)
        )
        #expect(day == plain, "the events change nothing about the day the app reads")
    }
}

// MARK: - Fakes

/// Apple Health in memory: each anchor is the count of events already read.
actor MealFakeReader: NutritionMealReading {
    private enum CorrelationEvent { case added(FoodCorrelationRecord), deleted(UUID) }
    private enum LooseEvent { case added(DietaryMealSample), deleted(UUID) }

    private var correlationLog: [CorrelationEvent] = []
    private var correlationsNow: [UUID: FoodCorrelationRecord] = [:]
    private var looseLog: [LooseEvent] = []
    private var looseNow: [UUID: DietaryMealSample] = [:]
    private(set) var reads = 0
    /// Nutrients the person has withdrawn: HealthKit then answers without them,
    /// without an error and without reporting a deletion.
    private var withdrawn: Set<NutrientCode> = []
    private var correlationsWithdrawn = false

    func withdraw(_ nutrients: Set<NutrientCode>, correlations: Bool = false) {
        withdrawn = nutrients
        correlationsWithdrawn = correlations
    }

    func addCorrelation(_ record: FoodCorrelationRecord) {
        correlationLog.append(.added(record))
        correlationsNow[record.id] = record
    }

    func deleteCorrelation(_ id: UUID) {
        correlationLog.append(.deleted(id))
        correlationsNow[id] = nil
    }

    /// Back in Apple Health without HealthKit reporting it as new.
    func restoreCorrelation(_ record: FoodCorrelationRecord) {
        correlationsNow[record.id] = record
    }

    /// Not readable any more, without HealthKit reporting a deletion.
    func hideCorrelation(_ id: UUID) {
        correlationsNow[id] = nil
    }

    func restoreLoose(_ sample: DietaryMealSample) {
        looseNow[sample.id] = sample
    }

    func addLoose(_ samples: [DietaryMealSample]) {
        for sample in samples {
            looseLog.append(.added(sample))
            looseNow[sample.id] = sample
        }
    }

    func deleteLoose(_ id: UUID) {
        looseLog.append(.deleted(id))
        looseNow[id] = nil
    }

    private static func position(_ anchor: Data?) -> Int {
        anchor.flatMap { String(bytes: $0, encoding: .utf8) }.flatMap { Int($0) } ?? 0
    }

    func correlationChanges(after anchor: Data?, limit: Int) async throws -> FoodCorrelationPage {
        reads += 1
        let start = Self.position(anchor)
        let page = Array(correlationLog.dropFirst(start).prefix(limit))
        var added: [FoodCorrelationRecord] = []
        var deleted: [UUID] = []
        for event in page {
            switch event {
            case let .added(record): added.append(record)
            case let .deleted(id): deleted.append(id)
            }
        }
        if correlationsWithdrawn {
            return FoodCorrelationPage(correlations: [], deleted: [], anchor: Data(String(correlationLog.count).utf8), read: 0)
        }
        return FoodCorrelationPage(correlations: added, deleted: deleted, anchor: Data(String(start + page.count).utf8), read: page.count)
    }

    func correlations(withIDs ids: [UUID]) async throws -> [FoodCorrelationRecord] {
        reads += 1
        return ids.compactMap { correlationsNow[$0] }
    }

    func looseChanges(after anchor: Data?, since: Date, limit: Int) async throws -> LooseSamplePage {
        reads += 1
        let start = Self.position(anchor)
        let page = Array(looseLog.dropFirst(start).prefix(limit))
        var added: [DietaryMealSample] = []
        var deleted: [UUID] = []
        for event in page {
            switch event {
            case let .added(sample) where withdrawn.contains(sample.code): break
            case let .added(sample) where sample.start >= since: added.append(sample)
            case .added: break
            case let .deleted(id): deleted.append(id)
            }
        }
        return LooseSamplePage(
            samples: added, deleted: deleted, anchor: Data(String(start + page.count).utf8),
            read: withdrawn.isEmpty ? page.count : added.count + deleted.count
        )
    }

    func looseSamples(from: Date, to: Date) async throws -> [DietaryMealSample] {
        reads += 1
        return looseNow.values.filter { $0.start >= from && $0.end <= to && !withdrawn.contains($0.code) }
    }
}

/// Records every call's request (decoded back from the body) and answers.
actor MealFakeUploader: NutritionMealUploading {
    private let answer: @Sendable (MealBatchRequest) throws -> MealBatchResponse
    private(set) var calls: [MealBatchRequest] = []

    init(answer: @escaping @Sendable (MealBatchRequest) throws -> MealBatchResponse) {
        self.answer = answer
    }

    func upload(_ body: Data) async throws -> MealBatchResponse {
        let request = (try? JSONDecoder().decode(MealBatchRequest.self, from: body)) ?? MealBatchRequest(meals: [], deletes: [])
        calls.append(request)
        return try answer(request)
    }
}
