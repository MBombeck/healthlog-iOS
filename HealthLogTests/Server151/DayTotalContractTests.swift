import Foundation
@testable import HealthLog
import Testing

/// The server's own example files for the day totals (contract
/// "leere-tagessumme", `Fixtures/ServerContracts/v1.51.0/day-totals`): what the
/// app sends is what stands there, and every answer there means what the app
/// takes it for.
@Suite("Day totals against the server's 1.51.0 examples")
struct DayTotalContractTests {
    private static let owner = "account-a"

    private static func instant(_ value: String) throws -> Date {
        try #require(ISO8601DateFormatter.fractional.date(from: value))
    }

    private static func defaults(_ keys: [String]) throws -> UserDefaults {
        let defaults = try #require(UserDefaults(suiteName: "day-total-contract-\(UUID().uuidString)"))
        defaults.set(keys, forKey: KnownServerVersion.capabilitiesDefaultsKey)
        return defaults
    }

    /// The content of a body, with whole seconds written the app's way.
    private static func content(_ data: Data) throws -> NSDictionary {
        let text = String(bytes: data, encoding: .utf8)?.replacingOccurrences(of: ".000Z", with: "Z") ?? ""
        return try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary)
    }

    private static func example(_ name: String) throws -> NSDictionary {
        try content(Contract151.file("day-totals/\(name).request.json"))
    }

    struct Case: Sendable, CustomTestStringConvertible {
        let name: String
        /// What this device sent before, `nil` for a new one.
        let before: Double?
        let total: Double
        let computedAt: String
        /// What it knows after the answer.
        let after: Double?
        /// Sent after `before`, without an answer.
        var open: Double?

        var testDescription: String {
            name
        }
    }

    // MARK: - Nutrients

    @Test("nutrients: request and answer", arguments: [
        Case(name: "first", before: nil, total: 80, computedAt: "2026-12-23T21:00:00.000Z", after: 80),
        Case(name: "same-device-lower", before: 80, total: 20, computedAt: "2026-12-24T09:05:00.000Z", after: 20),
        Case(name: "lost-answer-list", before: 18, total: 15, computedAt: "2026-12-24T09:08:00.000Z", after: 15, open: 20),
        Case(name: "emptied-day", before: 15, total: 0, computedAt: "2026-12-24T09:12:00.000Z", after: 0),
        Case(name: "stale", before: 80, total: 20, computedAt: "2026-12-23T18:00:00.000Z", after: 80)
    ])
    func nutrients(_ example: Case) throws {
        let totals = try NutrientDayTotals(
            defaults: Self.defaults(["nutrients.replaces", "nutrients.computed-at"]), ledger: .onDevice(), ownerID: Self.owner
        )
        let now = try Self.instant(example.computedAt)
        let entry = { NutrientIntakeEntryDTO(day: "2026-12-23", nutrient: .protein, unit: "g", amount: $0) }
        if let before = example.before { totals.rememberStored([entry(before)], now: now) }
        if let open = example.open { totals.open([entry(open)], now: now) }

        let sent = totals.stamped([entry(example.total)], computedAt: now)
        let body = try JSONEncoder.hlDefault.encode(NutrientBatchRequestDTO(entries: sent))
        #expect(try Self.content(body) == Self.example("nutrients-batch.\(example.name)"))

        let answer: NutrientBatchResponseDTO = try Contract151.answer("day-totals/nutrients-batch.\(example.name)")
        totals.remember(sent, answer: answer, now: now)
        #expect(totals.ledger.sums(.nutrients, ownerID: Self.owner)["protein|2026-12-23"]?.amount == example.after)
        let split = NutrientDailySyncCoordinator.classifySkips(answer, posted: sent)
        #expect(split.terminal.isEmpty && split.transient.isEmpty, "nothing to register, nothing to send again")
    }

    @Test("nutrients: a new device's lower total is refused alone")
    func nutrientsNewDevice() throws {
        let totals = try NutrientDayTotals(
            defaults: Self.defaults(["nutrients.replaces", "nutrients.computed-at"]), ledger: .onDevice(), ownerID: Self.owner
        )
        let now = try Self.instant("2026-12-24T09:00:00.000Z")
        let sent = totals.stamped([
            .init(day: "2026-12-23", nutrient: .protein, unit: "g", amount: 20),
            .init(day: "2026-12-23", nutrient: .carbohydrates, unit: "g", amount: 30)
        ], computedAt: now)
        let body = try JSONEncoder.hlDefault.encode(NutrientBatchRequestDTO(entries: sent))
        #expect(try Self.content(body) == Self.example("nutrients-batch.new-device-lower"))
        let answer: NutrientBatchResponseDTO = try Contract151.answer("day-totals/nutrients-batch.new-device-lower")
        totals.remember(sent, answer: answer, now: now)
        #expect(Array(totals.ledger.sums(.nutrients, ownerID: Self.owner).keys) == ["carbohydrates|2026-12-23"])
        #expect(NutrientDailySyncCoordinator.classifySkips(answer, posted: sent).transient.isEmpty)
    }

    // MARK: - stats:

    private static let steps = "HKQuantityTypeIdentifierStepCount"

    private static func stats(_ total: Double, day: String = "2026-12-19") throws -> HealthKitBatchEntryDTO {
        try HealthKitBatchEntryDTO(
            hkIdentifier: steps, value: total, unit: "count",
            startDate: instant(day + "T00:00:00.000Z"), endDate: instant(day + "T20:00:00.000Z"),
            externalId: "stats:\(steps):\(day)"
        )
    }

    private static func sent(
        _ entries: [HealthKitBatchEntryDTO],
        ledger: DayTotalLedger,
        computedAt: String,
        keys: [String] = [StatsDayTotalReplaces.capability]
    ) throws -> [HealthKitBatchEntryDTO] {
        let defaults = try defaults(keys)
        let now = try instant(computedAt)
        return entries.map {
            StatsDayTotalReplaces.stamp($0.withComputedAt(now), ledger: ledger, ownerID: owner, defaults: defaults)
        }
    }

    @Test("stats: request and answer", arguments: [
        Case(name: "first", before: nil, total: 9123, computedAt: "2026-12-19T21:00:00.000Z", after: 9123),
        Case(name: "same-device-lower", before: 9123, total: 700, computedAt: "2026-12-24T09:05:00.000Z", after: 700),
        Case(name: "lost-answer-list", before: 650, total: 600, computedAt: "2026-12-24T09:08:00.000Z", after: 600, open: 700),
        Case(name: "emptied-day", before: 600, total: 0, computedAt: "2026-12-24T09:12:00.000Z", after: 0),
        Case(name: "stale", before: nil, total: 9123, computedAt: "2026-12-19T21:00:00.000Z", after: nil)
    ])
    func stats(_ example: Case) throws {
        let ledger = DayTotalLedger.onDevice()
        let now = try Self.instant(example.computedAt)
        if let before = example.before {
            ledger.remember(
                [.init(series: Self.steps, day: "2026-12-19", amount: before, unit: "count")],
                family: .measurements, ownerID: Self.owner, now: now
            )
        }
        if let open = example.open {
            try StatsDayTotalReplaces.open([Self.stats(open)], ledger: ledger, ownerID: Self.owner, now: now)
        }
        let sent = try Self.sent([Self.stats(example.total)], ledger: ledger, computedAt: example.computedAt)
        let body = try JSONEncoder.hlBatch.encode(HealthKitBatchPayload(entries: sent))
        #expect(try Self.content(body) == Self.example("measurements-batch.\(example.name)"))

        let answer: HealthKitBatchResponseDTO = try Contract151.answer("day-totals/measurements-batch.\(example.name)")
        try MeasurementBatchAcceptance.validate(postedCount: 1, postedExternalIds: sent.map(\.externalId), response: answer)
        StatsDayTotalReplaces.remember([.init(chunk: sent, response: answer)], ledger: ledger, ownerID: Self.owner, now: now)
        #expect(ledger.sums(.measurements, ownerID: Self.owner)["\(Self.steps)|2026-12-19"]?.amount == example.after)
    }

    @Test("stats: a new device's lower total is final for its row and holds nothing")
    func statsNewDevice() throws {
        let ledger = DayTotalLedger.onDevice()
        let sent = try Self.sent(
            [Self.stats(300), Self.stats(4000, day: "2026-12-20")], ledger: ledger, computedAt: "2026-12-24T09:00:00.000Z"
        )
        let body = try JSONEncoder.hlBatch.encode(HealthKitBatchPayload(entries: sent))
        #expect(try Self.content(body) == Self.example("measurements-batch.new-device-lower"))
        let answer: HealthKitBatchResponseDTO = try Contract151.answer("day-totals/measurements-batch.new-device-lower")
        try MeasurementBatchAcceptance.validate(postedCount: 2, postedExternalIds: sent.map(\.externalId), response: answer)
        try StatsDayTotalReplaces.remember(
            [.init(chunk: sent, response: answer)], ledger: ledger, ownerID: Self.owner, now: Self.instant("2026-12-24T09:00:00.000Z")
        )
        #expect(Array(ledger.sums(.measurements, ownerID: Self.owner).keys) == ["\(Self.steps)|2026-12-20"])
        #expect(MeasurementBatchAcceptance.isDropped(skipReason: "lower_than_stored"), "never in the list of refusals")
    }

    @Test("stats: without the key the field is absent")
    func statsWithoutTheKey() throws {
        let sent = try Self.sent([Self.stats(500)], ledger: .onDevice(), computedAt: "2026-12-24T10:00:00.000Z", keys: [])
        let body = try JSONEncoder.hlBatch.encode(HealthKitBatchPayload(entries: sent))
        #expect(try Self.content(body) == Self.example("measurements-batch.without-field"))
    }

    @Test("only day totals name a total", arguments: [
        ("stats:HKQuantityTypeIdentifierStepCount:2026-12-19", true),
        ("stats:HKQuantityTypeIdentifierStepCount:2026-12-19T07", false),
        ("stats:HKQuantityTypeIdentifierHeartRate:2026-12-19T07:10:00.000Z", false),
        ("2B1F0D5E-0000-4000-8000-000000000000", false)
    ])
    func onlyDayTotals(externalId: String, isDayTotal: Bool) {
        #expect((StatsDayTotalReplaces.identity(of: externalId) != nil) == isDayTotal)
    }

    @Test("a kept day total goes out later without a claim, and never with the one it was kept with")
    func keptRow() throws {
        let kept = try Self.stats(500).withReplaces(.known([9000]))
        let open = try Self.defaults([StatsDayTotalReplaces.capability])
        #expect(StatsDayTotalReplaces.withoutClaim(kept, defaults: open).replaces == .unknown)
        #expect(try StatsDayTotalReplaces.withoutClaim(kept, defaults: Self.defaults([])).replaces == nil)
        #expect(HealthKitSkippedEntry(entry: kept, reason: "value_out_of_range").entry?.replaces == nil)
    }

    // MARK: - Deleting stats: rows

    @Test("deleting stats rows names when they read empty, and nothing for an older server")
    func statsDeletion() throws {
        let ids = ["stats:\(Self.steps):2026-12-19"]
        let body = try JSONEncoder.hlDefault.encode(ExternalIDBatch(externalIds: ids, computedAt: Self.instant("2026-12-24T09:12:00.000Z")))
        #expect(try Self.content(body) == Self.example("measurements-by-external-ids.computed-at"))
        #expect(try Contract151.sent(JSONEncoder.hlDefault.encode(ExternalIDBatch(externalIds: ids))) == #"{"externalIds":["\#(ids[0])"]}"#)
        #expect(try StatsDeletionComputedAt.isSent(defaults: Self.defaults(["measurements.stats-deletion-computed-at"])))
        #expect(try !StatsDeletionComputedAt.isSent(defaults: Self.defaults([])))
        // What was summed before the deletion and arrives after it is settled.
        let late: HealthKitBatchResponseDTO = try Contract151.answer("day-totals/measurements-batch.stale-after-delete")
        try MeasurementBatchAcceptance.validate(postedCount: 1, postedExternalIds: ids, response: late)
    }

    // MARK: - Meals

    @Test("meals: back after the source's deletion, never after one in HealthLog")
    func meals() throws {
        let meal = MealEntryPayload(
            externalId: "6F1C2D3E-0A1B-4C5D-8E9F-001122334455", occurredAt: "2026-12-23T12:30:00.000Z", endedAt: nil,
            name: "Lentil soup", mealType: "lunch", nutrients: ["energy": .init(amount: 520, unit: "kcal")]
        )
        let sent = try JSONSerialization.jsonObject(with: NutritionMealBatching.body(for: [.meal(meal)])) as? NSDictionary
        let example = try JSONSerialization.jsonObject(
            with: Contract151.file("day-totals/nutrition-meals-batch.source-resend.request.json")
        ) as? NSDictionary
        #expect(sent?["meals"] as? NSArray == example?["meals"] as? NSArray)

        let classify = { (name: String, batch: [MealBatchItem]) in
            try MealBatchOutcome.classify(Contract151.answer("day-totals/nutrition-meals-batch.\(name)"), batch: batch)
        }
        #expect(try classify("source-delete", [.delete(meal.externalId)]).notHeld.isEmpty)
        #expect(try classify("source-resend", [.meal(meal)]).stored == [meal.externalId])
        for name in ["after-healthlog-delete", "after-healthlog-delete-and-purge"] {
            let erased = try classify(name, [.meal(meal)])
            #expect(erased.staysDeleted == [meal.externalId])
            #expect(erased.stored.isEmpty && erased.states.isEmpty && erased.resend.isEmpty)
        }
    }

    /// The meals of the state examples, as the server's tests sent them.
    private static func meal(_ nutrients: [String: MealNutrientAmount]) -> MealEntryPayload {
        MealEntryPayload(
            externalId: "hkg:" + String(repeating: "c", count: 64), occurredAt: "2026-12-23T18:30:00.000Z", endedAt: nil,
            name: "Salad", mealType: "dinner", nutrients: nutrients
        )
    }

    /// Sends `meals` as the example says and folds its answer in.
    private static func exchange(_ name: String, _ meals: [MealEntryPayload], _ states: NutritionMealStates) throws -> MealBatchOutcome {
        let batch = states.stamped(meals.map(MealBatchItem.meal))
        states.open(batch)
        let body = try content(NutritionMealBatching.body(for: batch))
        let example = try example("nutrition-meals-batch.\(name)")
        #expect(body["meals"] as? NSArray == example["meals"] as? NSArray, "\(name)")
        let outcome = try MealBatchOutcome.classify(Contract151.answer("day-totals/nutrition-meals-batch.\(name)"), batch: batch)
        states.settle(batch, outcome)
        return outcome
    }

    @Test("meals: the state is named as the server gave it, and a refusal is final")
    func mealStates() throws {
        let now = try Self.instant("2026-12-24T09:00:00.000Z")
        let states = NutritionMealStates(ledger: .onDevice(), ownerID: Self.owner, isSent: true, now: now)
        let known = { states.ledger.meals(ownerID: Self.owner).values.compactMap(\.state) }
        let energy = MealNutrientAmount(amount: 410, unit: "kcal"), protein = MealNutrientAmount(amount: 12.5, unit: "g")
        let part = Self.meal(["energy": energy, "protein": protein])
        let full = Self.meal(["energy": energy, "protein": protein, "sodium": .init(amount: 300, unit: "mg")])

        // A phone that knows only a part.
        let oats = MealEntryPayload(
            externalId: "9A8B7C6D-0A1B-4C5D-8E9F-001122334455", occurredAt: "2026-12-23T08:00:00.000Z", endedAt: nil,
            name: "Oats", mealType: "breakfast", nutrients: ["energy": .init(amount: 300, unit: "kcal")]
        )
        let refused = try Self.exchange("state-part-refused", [part, oats], states)
        #expect(refused.skipped == 1 && refused.inserted == 1 && refused.resend.isEmpty, "done, not sent again")
        #expect(known().isEmpty, "no state from the other meal's answer")

        // It got the whole meal since; then a part is really gone.
        #expect(try Self.exchange("state-growing", [full], states).updated == 1)
        #expect(known() == ["w4KvkcqnmG7bpS7X-pWUbg"])
        #expect(try Self.exchange("state-named", [part], states).updated == 1)
        #expect(known() == ["qfsNfa8hWPTUTgmP8-4cqL"])

        states.ledger.forget(ownerID: Self.owner, families: [.meals])
        #expect(try Self.exchange("state-first", [full], states).inserted == 1)
        #expect(known() == ["w4KvkcqnmG7bpS7X-pWUbg"])
    }

    @Test("meals: a list of states reads and writes like the example's")
    func mealStateList() throws {
        let file = try Contract151.file("day-totals/nutrition-meals-batch.state-lost-answer-list.request.json")
        let object = try #require(JSONSerialization.jsonObject(with: file) as? [String: Any])
        let meal = try #require((object["meals"] as? [Any])?.first)
        let read = try JSONDecoder().decode(MealEntryPayload.self, from: JSONSerialization.data(withJSONObject: meal))
        #expect(read.replaces == .known(["w4KvkcqnmG7bpS7X-pWUbg", "qfsNfa8hWPTUTgmP8-4cqL"]))
        #expect(try Self.content(JSONEncoder().encode(read)) == Self.content(JSONSerialization.data(withJSONObject: meal)))
    }
}
