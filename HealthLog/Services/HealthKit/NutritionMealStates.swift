import Foundation

/// `replaces` and `state` on the meals of loose samples (server 1.51.0).
///
/// A meal is replaced whole, and a group of loose samples has the same id on
/// every phone, so a phone that knows a part of it would take the rest away.
/// The server answers each stored meal with a `state`; a meal that lost
/// something is taken only from a device that names that state, and is answered
/// `skipped`, `would_lose_nutrients` otherwise. That answer is final.
///
/// A food correlation never changes after it was written. One that comes with
/// less is one this phone cannot read whole, so it always goes out with `null`
/// and its state is not kept.
///
/// The state only comes with the answer. When the answer gets lost, the meal's
/// next body names a state that may no longer stand there, and would be refused
/// for good. So the unanswered body is kept, and goes out once more before a
/// different one (``unanswered(before:)``): it changes nothing where it had
/// arrived, and its answer brings the state.
struct NutritionMealStates {
    static let capability = "nutrition.meal-replaces"

    static func isSent(defaults: UserDefaults = .standard) -> Bool {
        KnownServerVersion.hasCapability(capability, defaults: defaults)
    }

    let ledger: DayTotalLedger
    let ownerID: String
    /// The server lists ``capability``. Without it the field would refuse the
    /// whole call.
    let isSent: Bool
    let now: Date

    /// `batch` as it goes out. A meal that already says ``Replaces/unknown``
    /// keeps that, whatever is remembered.
    func stamped(_ batch: [MealBatchItem]) -> [MealBatchItem] {
        let known = isSent ? ledger.meals(ownerID: ownerID) : [:]
        return batch.map { item in
            guard case var .meal(meal) = item else { return item }
            let state = known[Self.key(meal)]?.state
            meal.replaces = isSent ? meal.replaces ?? MealReplaces(state.map { [$0] } ?? []) : nil
            return .meal(meal)
        }
    }

    /// The earlier bodies of these meals that got no answer and are not what
    /// goes out now.
    func unanswered(before items: [MealBatchItem]) -> [MealBatchItem] {
        guard isSent else { return [] }
        let known = ledger.meals(ownerID: ownerID)
        return Self.loose(items).compactMap { meal in
            guard let body = known[Self.key(meal)]?.open, body != Self.body(meal) else { return nil }
            return (try? JSONDecoder().decode(MealEntryPayload.self, from: body)).map(MealBatchItem.meal)
        }
    }

    /// Whether the server never answered this device for the meal. Such a meal
    /// goes out once as it is: after an update, or on a phone set up from a
    /// backup, the app would otherwise have no state when something of it is
    /// deleted.
    func isUnasked(_ meal: MealEntryPayload) -> Bool {
        isSent && ledger.meals(ownerID: ownerID)[Self.key(meal)]?.isAnswered != true
    }

    /// Before the request, with the batch as stamped.
    func open(_ batch: [MealBatchItem]) {
        let meals = Self.loose(batch)
        guard isSent, !meals.isEmpty else { return }
        ledger.updateMeals(ownerID: ownerID, now: now) { known in
            for meal in meals {
                let key = Self.key(meal)
                // Said to be unknown: what is remembered was not proven.
                let state = meal.replaces == .unknown ? nil : known[key]?.state
                known[key] = .init(state: state, open: Self.body(meal), isAnswered: known[key]?.isAnswered ?? false)
            }
        }
    }

    /// After the answer. `upsert_failed` says nothing about an earlier body, so
    /// the open one stays; a refusal keeps the state that was known.
    func settle(_ batch: [MealBatchItem], _ outcome: MealBatchOutcome) {
        let meals = Self.loose(batch)
        let deleted = Set(batch.compactMap(\.deletedID)).subtracting(outcome.pendingDeletes)
        guard !meals.isEmpty || !deleted.isEmpty else { return }
        ledger.updateMeals(ownerID: ownerID, now: now) { known in
            for meal in meals where !outcome.resend.contains(meal.externalId) {
                let key = Self.key(meal)
                let isStored = outcome.stored.contains(meal.externalId)
                let state = isStored ? outcome.states[meal.externalId] : known[key]?.state
                known[key] = .init(state: state, isAnswered: isSent || state != nil)
            }
            known = known.filter { entry in !deleted.contains { entry.key.hasPrefix($0 + "|") } }
        }
    }

    // MARK: - Parts

    private static func loose(_ items: [MealBatchItem]) -> [MealEntryPayload] {
        items.compactMap { item in
            guard case let .meal(meal) = item, meal.externalId.hasPrefix(LooseMealKey.idPrefix) else { return nil }
            return meal
        }
    }

    private static func key(_ meal: MealEntryPayload) -> String {
        DayTotalLedger.key(series: meal.externalId, day: String(meal.occurredAt.prefix(10)))
    }

    private static func body(_ meal: MealEntryPayload) -> Data? {
        var meal = meal
        meal.replaces = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(meal)
    }
}
