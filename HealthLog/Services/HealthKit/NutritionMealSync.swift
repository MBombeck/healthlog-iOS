import CryptoKit
import Foundation

// Meals from Apple Health into HealthLog (server 1.50.0, contract #208:
// `POST /api/nutrition/meals/batch`, feature key `nutrition.meals`).
//
// A meal is a detail layer under the nutrient day totals: the day totals keep
// going to `POST /api/nutrients/batch` unchanged, and a meal is never added to
// them. Two shapes reach Apple Health:
//
//   * a food correlation (`HKCorrelationTypeIdentifierFood`) that holds the
//     food's dietary samples; its UUID is the `externalId`;
//   * loose dietary samples with no correlation (Cronometer writes these),
//     grouped by source, start, end and food name into one meal whose
//     `externalId` is `hkg:` plus a SHA-256 of that key.
//
// Everything here is plain values, so the mapping, the grouping, the batching
// and the reading of each answer are testable without HealthKit. The
// HealthKit half is `NutritionMealReader`.

/// Whether the server takes meals.
enum NutritionMealsGate {
    /// The `features` entry of `GET /api/version` (contract #208).
    static let capability = "nutrition.meals"

    /// Only a server that lists the key has the routes; an older one answers
    /// 404 on every one of them.
    static func serverTakesMeals(defaults: UserDefaults = .standard) -> Bool {
        KnownServerVersion.hasCapability(capability, defaults: defaults)
    }
}

/// Whether a meal this app deleted may come back (server 1.51.0).
///
/// Such a server takes the same id again after a deletion of the source, and
/// never after a deletion in HealthLog (`skipped`, `deleted`). It fetches
/// nothing itself: the app sends the meal once Apple Health shows it again.
///
/// Only what this build noted when it sent the deletion is offered. Nothing
/// goes out because of an update: the server replaces a meal whole, and a phone
/// whose Apple Health still fills up would replace a full one by a part.
enum NutritionMealReturns {
    static let capability = "nutrition.meal-source-deletions"
    /// How long a deletion is remembered. A meal the person deleted in
    /// HealthLog stays away for good, however late it is offered.
    static let horizon: TimeInterval = 60 * 24 * 3600

    static func serverReopens(defaults: UserDefaults = .standard) -> Bool {
        KnownServerVersion.hasCapability(capability, defaults: defaults)
    }

    /// `keys` in runs without a gap of more than a day, so that a few meals
    /// weeks apart are not read as one span of weeks.
    static func runs(_ keys: Set<LooseMealKey>) -> [Set<LooseMealKey>] {
        var runs: [Set<LooseMealKey>] = []
        var lastStart = Date.distantPast
        for key in keys.sorted(by: { $0.start < $1.start }) {
            if key.start.timeIntervalSince(lastStart) > 24 * 3600 { runs.append([]) }
            runs[runs.count - 1].insert(key)
            lastStart = key.start
        }
        return runs
    }
}

/// A meal deleted on the server because Apple Health reported it gone.
struct MealSourceDeletion: Codable, Sendable, Equatable {
    let externalId: String
    /// `nil` for a food correlation; its id is the sample's UUID.
    let key: LooseMealKey?
    /// The samples of a loose meal HealthKit did not report deleted: it only
    /// failed to show them. The meal comes back with all of them or not at all.
    var hidden: Set<UUID> = []
    let at: Date
}

// MARK: - What HealthKit hands over

/// One dietary quantity sample, already in its catalog unit.
struct DietaryMealSample: Sendable, Equatable {
    let id: UUID
    let code: NutrientCode
    /// In the catalog's canonical unit for ``code``.
    let amount: Double
    let start: Date
    let end: Date
    /// The writing app's bundle identifier.
    let sourceBundle: String
    /// `HKMetadataKeyFoodType`.
    let foodType: String?
    /// The writing app's own meal word, where its metadata carries one.
    let mealType: String?
}

/// One `HKCorrelationTypeIdentifierFood` sample with the members HealthLog
/// may read (HealthKit leaves out members of types without a read grant).
struct FoodCorrelationRecord: Sendable, Equatable {
    let id: UUID
    let start: Date
    let end: Date
    let foodType: String?
    let mealType: String?
    let members: [DietaryMealSample]
}

// MARK: - The wire

struct MealNutrientAmount: Codable, Sendable, Equatable {
    let amount: Double
    let unit: String
}

/// One meal of `POST /api/nutrition/meals/batch`.
struct MealEntryPayload: Codable, Sendable, Equatable {
    let externalId: String
    let occurredAt: String
    let endedAt: String?
    let name: String?
    let mealType: String
    let nutrients: [String: MealNutrientAmount]
    /// The state this device knows the stored meal to have (server 1.51.0,
    /// ``NutritionMealStates``). Omitted while the server does not take it.
    var replaces: MealReplaces?
}

typealias MealReplaces = Replaces<String>

struct MealBatchRequest: Codable, Sendable, Equatable {
    let meals: [MealEntryPayload]
    let deletes: [String]
}

/// `data` of the batch answer.
struct MealBatchResponse: Decodable, Sendable, Equatable {
    struct MealResult: Decodable, Sendable, Equatable {
        let index: Int
        let status: String
        let id: String?
        let reason: String?
        /// Names what the meal holds now (server 1.51.0). Kept as it is, never
        /// built, compared or logged.
        var state: String?
    }

    struct DeleteResult: Decodable, Sendable, Equatable {
        let index: Int
        let status: String
    }

    let meals: [MealResult]
    let deletes: [DeleteResult]
}

// MARK: - Mapping

enum NutritionMealMapping {
    /// The catalog rows a meal carries, by HealthKit identifier: the
    /// micronutrients, water, caffeine, energy and the macros, in the units
    /// the day-total batch pins.
    static let catalogByIdentifier: [String: NutrientCatalogItem] = Dictionary(
        uniqueKeysWithValues: NutrientCatalog.syncItems(includingMacros: true)
            .filter(\.code.isSyncable)
            .map { ($0.hkIdentifier, $0) }
    )

    static let unitByCode: [NutrientCode: String] = Dictionary(
        uniqueKeysWithValues: catalogByIdentifier.values.map { ($0.code, $0.unit) }
    )

    /// A loose group is a meal only with a name or one of these: a lone water
    /// or caffeine sample from a drinking app is not a meal.
    static let mealDefiningCodes: Set<NutrientCode> = [.energy, .protein, .carbohydrates, .fat]

    /// The server keeps at most 200 characters of a name.
    static let maxNameLength = 200

    /// Metadata keys some writers use for their meal word. HealthKit has no
    /// standard one; without a match the meal is `unknown`.
    static let mealTypeMetadataKeys = ["HKFoodMeal", "HKMetadataKeyFoodMeal", "meal", "Meal", "mealType", "MealType", "meal_type"]

    static func wireTime(_ date: Date) -> String {
        // `2026-12-01T12:31:00.000Z`: UTC with milliseconds.
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    /// The writer's meal word as the server's enum.
    static func mealType(_ raw: String?) -> String {
        guard let word = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !word.isEmpty else {
            return "unknown"
        }
        if word.contains("breakfast") || word.contains("frühstück") { return "breakfast" }
        if word.contains("lunch") || word.contains("mittag") { return "lunch" }
        if word.contains("dinner") || word.contains("supper") || word.contains("abend") { return "dinner" }
        if word.contains("snack") { return "snack" }
        return "unknown"
    }

    static func name(_ raw: String?) -> String? {
        guard let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return String(name.prefix(maxNameLength))
    }

    /// The sum of the samples per code, in catalog units. Summed in a fixed
    /// order and rounded, so the same samples always give the same amounts and
    /// a re-send answers `unchanged`.
    static func nutrients(_ samples: [DietaryMealSample]) -> [String: MealNutrientAmount] {
        var sums: [NutrientCode: Double] = [:]
        for sample in samples.sorted(by: { $0.id.uuidString < $1.id.uuidString }) where sample.amount >= 0 {
            guard unitByCode[sample.code] != nil else { continue }
            sums[sample.code, default: 0] += sample.amount
        }
        var result: [String: MealNutrientAmount] = [:]
        for (code, sum) in sums {
            guard let unit = unitByCode[code] else { continue }
            result[code.rawValue] = MealNutrientAmount(amount: (sum * 1_000_000).rounded() / 1_000_000, unit: unit)
        }
        return result
    }

    /// One food correlation as a meal; `nil` when nothing readable and no
    /// name is left (the server would skip it `empty`).
    static func meal(from correlation: FoodCorrelationRecord) -> MealEntryPayload? {
        let nutrients = nutrients(correlation.members)
        let name = name(correlation.foodType ?? correlation.members.lazy.compactMap(\.foodType).first)
        guard !nutrients.isEmpty || name != nil else { return nil }
        return MealEntryPayload(
            externalId: correlation.id.uuidString,
            occurredAt: wireTime(correlation.start),
            endedAt: correlation.end > correlation.start ? wireTime(correlation.end) : nil,
            name: name,
            mealType: mealType(correlation.mealType ?? correlation.members.lazy.compactMap(\.mealType).first),
            nutrients: nutrients
        )
    }
}

// MARK: - Loose samples

/// What makes loose samples one meal: the same writer, the same start and end
/// and the same food name (agreed with the server team on 01.12.).
struct LooseMealKey: Hashable, Codable, Sendable {
    static let idPrefix = "hkg:"

    let sourceBundle: String
    let start: Date
    let end: Date
    let foodType: String?

    init(sourceBundle: String, start: Date, end: Date, foodType: String?) {
        self.sourceBundle = sourceBundle
        self.start = start
        self.end = end
        let trimmed = foodType?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.foodType = trimmed?.isEmpty == false ? trimmed : nil
    }

    init(_ sample: DietaryMealSample) {
        self.init(sourceBundle: sample.sourceBundle, start: sample.start, end: sample.end, foodType: sample.foodType)
    }

    /// `hkg:` plus the hex SHA-256 of `bundle|start|end|foodType`. Stable
    /// across reads and independent of which sample of the group is deleted.
    var externalId: String {
        let raw = [
            sourceBundle,
            NutritionMealMapping.wireTime(start),
            NutritionMealMapping.wireTime(end),
            foodType ?? ""
        ].joined(separator: "|")
        return Self.idPrefix + SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

enum NutritionMealGrouping {
    static func groups(_ samples: [DietaryMealSample]) -> [LooseMealKey: [DietaryMealSample]] {
        Dictionary(grouping: samples, by: LooseMealKey.init)
    }

    /// One group as a meal; `nil` when nothing of it is left. A group not
    /// sent before becomes a meal only with a name or an energy or macro
    /// sample; one already sent stays a meal while any nutrient is left, so
    /// it shrinks by an update and is never deleted and created again.
    static func meal(key: LooseMealKey, samples: [DietaryMealSample], alreadySent: Bool = false) -> MealEntryPayload? {
        let nutrients = NutritionMealMapping.nutrients(samples)
        let name = NutritionMealMapping.name(key.foodType)
        let codes = Set(samples.map(\.code))
        guard !nutrients.isEmpty else { return nil }
        guard alreadySent || name != nil || !codes.isDisjoint(with: NutritionMealMapping.mealDefiningCodes) else {
            return nil
        }
        return MealEntryPayload(
            externalId: key.externalId,
            occurredAt: NutritionMealMapping.wireTime(key.start),
            endedAt: key.end > key.start ? NutritionMealMapping.wireTime(key.end) : nil,
            name: name,
            mealType: NutritionMealMapping.mealType(samples.lazy.compactMap(\.mealType).first),
            nutrients: nutrients
        )
    }
}

/// The loose meals sent so far and the samples each held, so a deleted
/// sample (HealthKit hands back only its UUID) finds its meal again.
struct LooseMealIndex: Codable, Sendable, Equatable {
    struct Entry: Codable, Sendable, Equatable {
        let key: LooseMealKey
        /// The member UUIDs, 16 bytes each.
        var members: Data

        init(key: LooseMealKey, members: [UUID]) {
            self.key = key
            self.members = Self.pack(members)
        }

        var memberIDs: [UUID] {
            stride(from: 0, to: members.count - members.count % 16, by: 16).map { offset in
                members.subdata(in: offset ..< offset + 16).withUnsafeBytes { raw in
                    UUID(uuid: raw.loadUnaligned(as: uuid_t.self))
                }
            }
        }

        static func pack(_ ids: [UUID]) -> Data {
            var data = Data(capacity: ids.count * 16)
            for id in ids.sorted(by: { $0.uuidString < $1.uuidString }) {
                withUnsafeBytes(of: id.uuid) { data.append(contentsOf: $0) }
            }
            return data
        }
    }

    /// By `externalId`.
    var entries: [String: Entry] = [:]

    /// How long a sent meal stays findable for a deleted sample.
    static let horizon: TimeInterval = 90 * 24 * 3600

    /// The keys whose meal held one of `deleted`.
    func keys(holding deleted: [UUID]) -> Set<LooseMealKey> {
        guard !deleted.isEmpty else { return [] }
        let wanted = Set(deleted)
        return Set(entries.values.filter { !wanted.isDisjoint(with: $0.memberIDs) }.map(\.key))
    }

    /// The keys of meals that started at or after `date`.
    func keys(since date: Date) -> Set<LooseMealKey> {
        Set(entries.values.filter { $0.key.start >= date }.map(\.key))
    }

    func contains(_ key: LooseMealKey) -> Bool {
        entries[key.externalId] != nil
    }

    mutating func remember(_ key: LooseMealKey, members: [UUID]) {
        entries[key.externalId] = Entry(key: key, members: members)
    }

    mutating func forget(_ key: LooseMealKey) {
        entries[key.externalId] = nil
    }

    /// Takes samples HealthKit reported deleted out of a meal.
    mutating func drop(_ gone: Set<UUID>, from key: LooseMealKey) {
        guard !gone.isEmpty, let entry = entries[key.externalId] else { return }
        entries[key.externalId] = Entry(key: key, members: entry.memberIDs.filter { !gone.contains($0) })
    }

    /// Whether every sample of the meal was reported deleted while it was
    /// withheld.
    func isEmptied(_ key: LooseMealKey) -> Bool {
        entries[key.externalId]?.members.isEmpty == true
    }

    /// Whether the meal held a sample that `visible` does not show.
    func hides(_ key: LooseMealKey, from visible: [UUID]) -> Bool {
        !Set(entries[key.externalId]?.memberIDs ?? []).isSubset(of: visible)
    }

    /// Drops meals older than the horizon.
    mutating func prune(now: Date) {
        let floor = now.addingTimeInterval(-Self.horizon)
        entries = entries.filter { $0.value.key.start >= floor }
    }
}

// MARK: - Batching and the answer

/// One item of a call: a meal or a delete.
enum MealBatchItem: Sendable, Equatable {
    case meal(MealEntryPayload)
    case delete(String)

    var externalId: String {
        switch self {
        case let .meal(meal): meal.externalId
        case let .delete(id): id
        }
    }

    var deletedID: String? {
        guard case let .delete(id) = self else { return nil }
        return id
    }
}

enum NutritionMealBatching {
    /// The route's limit over `meals` and `deletes` together.
    static let maxItemsPerCall = 500

    static func batches(_ items: [MealBatchItem]) -> [[MealBatchItem]] {
        stride(from: 0, to: items.count, by: maxItemsPerCall).map {
            Array(items[$0 ..< min($0 + maxItemsPerCall, items.count)])
        }
    }

    static func request(for batch: [MealBatchItem]) -> MealBatchRequest {
        var meals: [MealEntryPayload] = []
        var deletes: [String] = []
        for item in batch {
            switch item {
            case let .meal(meal): meals.append(meal)
            case let .delete(id): deletes.append(id)
            }
        }
        return MealBatchRequest(meals: meals, deletes: deletes)
    }

    static func body(for batch: [MealBatchItem]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(request(for: batch))
    }
}

/// What one or more calls settled and what goes out again.
struct MealBatchOutcome: Sendable, Equatable {
    var inserted = 0
    var updated = 0
    var unchanged = 0
    /// Skipped for good (``finalSkipReasons``), or refused alone.
    var skipped = 0
    var deleted = 0
    /// `upsert_failed`, a reason this build does not know, or no answer for
    /// the meal: sent again.
    var resend: [String] = []
    /// Deletes without an answer: sent again.
    var pendingDeletes: [String] = []
    /// Ids the server has now (`inserted`, `updated`, `unchanged`).
    var stored: Set<String> = []
    /// The state of each stored meal, where the server names it.
    var states: [String: String] = [:]
    /// Ids that stay deleted (`skipped`, `deleted`).
    var staysDeleted: Set<String> = []
    /// Deletes of a meal the server did not have.
    var notHeld: Set<String> = []

    var settled: Int {
        inserted + updated + unchanged + skipped + deleted
    }

    /// The server could not write: meals wait and none was stored.
    var failedWhole: Bool {
        !resend.isEmpty && stored.isEmpty
    }

    /// `MEAL_SKIP_REASONS` of server 1.51.0 without `upsert_failed`. Only a
    /// known reason is a no.
    static let finalSkipReasons: Set<String> = [
        "unit_mismatch", "unknown_nutrient", "value_out_of_range", "time_invalid", "empty", "deleted",
        // Server PR #2275: the server holds more of the meal than this device.
        "would_lose_nutrients", MeasurementBatchAcceptance.Reason.unwritable
    ]

    /// Reads one answer against the call it answers.
    static func classify(_ response: MealBatchResponse, batch: [MealBatchItem]) -> Self {
        let request = NutritionMealBatching.request(for: batch)
        var outcome = Self()
        var answeredMeals = Set<Int>()
        for result in response.meals where request.meals.indices.contains(result.index) {
            guard answeredMeals.insert(result.index).inserted else { continue }
            let id = request.meals[result.index].externalId
            outcome.noteFate(of: id, result)
            switch result.status {
            case "inserted": outcome.inserted += 1
            case "updated": outcome.updated += 1
            case "unchanged": outcome.unchanged += 1
            case "skipped" where result.reason.map(finalSkipReasons.contains) ?? false:
                outcome.skipped += 1
            default: outcome.resend.append(id)
            }
        }
        for index in request.meals.indices where !answeredMeals.contains(index) {
            outcome.resend.append(request.meals[index].externalId)
        }
        var answeredDeletes = Set<Int>()
        for result in response.deletes where request.deletes.indices.contains(result.index) {
            if answeredDeletes.insert(result.index).inserted { outcome.deleted += 1 }
            if result.status != "deleted" { outcome.notHeld.insert(request.deletes[result.index]) }
        }
        for index in request.deletes.indices where !answeredDeletes.contains(index) {
            outcome.pendingDeletes.append(request.deletes[index])
        }
        return outcome
    }

    private mutating func noteFate(of id: String, _ result: MealBatchResponse.MealResult) {
        if ["inserted", "updated", "unchanged"].contains(result.status) {
            stored.insert(id)
            states[id] = result.state
        }
        if result.status == "skipped", result.reason == "deleted" { staysDeleted.insert(id) }
    }

    mutating func add(_ other: Self) {
        inserted += other.inserted
        updated += other.updated
        unchanged += other.unchanged
        skipped += other.skipped
        deleted += other.deleted
        resend += other.resend
        pendingDeletes += other.pendingDeletes
        stored.formUnion(other.stored)
        states.merge(other.states) { _, newer in newer }
        staysDeleted.formUnion(other.staysDeleted)
        notHeld.formUnion(other.notHeld)
    }
}

/// How a failed call is handled.
enum MealCallFailure: Equatable {
    /// 403 `module.disabled`: stop syncing meals.
    case moduleDisabled
    /// The server read the body and refused it (400, 413, 422): halve the
    /// call; a single item refused this way is dropped.
    case refused
    /// No answer, a rate limit, a server error or a missing route: nothing
    /// moves, the next pass tries again.
    case hold

    static func of(_ error: Error) -> Self {
        guard let error = error as? HLError else { return .hold }
        switch error {
        case .moduleDisabled:
            return .moduleDisabled
        case let .server(status, code, _):
            if status == 403, code == "module.disabled" { return .moduleDisabled }
            return [400, 413, 422].contains(status) ? .refused : .hold
        default:
            return .hold
        }
    }
}

// MARK: - Cursor

/// Where the meal sync stands for one account.
struct NutritionMealCursor: Codable, Sendable, Equatable {
    /// The first pass sets it: loose samples before it are not read.
    var since: Date?
    var correlationAnchor: Data?
    var looseAnchor: Data?
    var resend: [String] = []
    var pendingDeletes: [String] = []
    var lastPass: Date?
    var lastSent = 0
    /// Meals this app deleted, until they are back or too old to come back.
    /// Optional, so a cursor written before 1.8 still reads.
    var sourceDeletions: [MealSourceDeletion]?
    /// Set when the cursor came from another phone (a restored backup), until
    /// the server lists `nutrition.meal-replaces`. Apple Health on this phone
    /// still fills up, and an older server replaces a meal whole. So there, a
    /// meal from before this instant is left as the server has it. With the key
    /// everything is read again from the start (``readAgain()``).
    var restoredAt: Date?
    /// Passes in a row that stopped because the server could write nothing.
    var failedPasses: Int?

    /// Passes in a row in which the server took nothing of the resend list.
    var failedResends: Int?

    /// Bounds both lists; a page that would push past it is not taken.
    static let maxOwed = 1000
    /// So many passes hold a page the server could not write. Then its meals go
    /// on the resend list, so one the server never takes does not keep the
    /// later ones away.
    static let maxFailedPasses = 5

    /// Forgets the position in Apple Health, and nothing that is named by id.
    mutating func readAgain() {
        correlationAnchor = nil
        looseAnchor = nil
        since = nil
        restoredAt = nil
    }

    /// Whether a page with this outcome is to be read again.
    mutating func holds(_ outcome: MealBatchOutcome) -> Bool {
        guard outcome.failedWhole else {
            if !outcome.stored.isEmpty { failedPasses = nil }
            return false
        }
        failedPasses = min((failedPasses ?? 0) + 1, Self.maxFailedPasses)
        return failedPasses != Self.maxFailedPasses
    }

    mutating func noteResend(_ outcome: MealBatchOutcome) {
        failedResends = outcome.failedWhole && outcome.resend.count > 1 ? (failedResends ?? 0) + 1 : nil
    }

    /// Whether the resend list is split down to single meals this time. Two that
    /// the server never takes, one in each half, look like a server that takes
    /// nothing, and would keep the good ones from arriving.
    var splitsResends: Bool {
        guard let failedResends, failedResends > 0 else { return false }
        return failedResends.isMultiple(of: Self.maxFailedPasses)
    }

    /// Meals that wait for Apple Health to show them whole. They leave half of
    /// the list to the ones the server owes an answer.
    mutating func wait(for ids: [String]) {
        let room = max(0, Self.maxOwed / 2 - resend.count)
        resend += Set(ids).subtracting(resend).sorted().prefix(room)
    }

    /// Folds one answered call in: `sent` with `index` as it was before them,
    /// `gone` the samples HealthKit reported deleted.
    mutating func noteDeletions(
        _ sent: [MealBatchItem],
        gone: Set<UUID>,
        outcome: MealBatchOutcome,
        index: LooseMealIndex,
        serverReopens: Bool,
        now: Date
    ) {
        var list = sourceDeletions ?? []
        // A server without the key refuses its own source's deletions too, so
        // there the refusal says nothing about who deleted the meal.
        let settled = outcome.stored.union(serverReopens ? outcome.staysDeleted : [])
        list.removeAll { settled.contains($0.externalId) }
        for case let .delete(id) in sent where !outcome.notHeld.contains(id) && !list.contains(where: { $0.externalId == id }) {
            let entry = index.entries[id]
            guard entry != nil || UUID(uuidString: id) != nil else { continue }
            let hidden = Set(entry?.memberIDs ?? []).subtracting(gone)
            list.append(MealSourceDeletion(externalId: id, key: entry?.key, hidden: hidden, at: now))
        }
        let floor = now.addingTimeInterval(-NutritionMealReturns.horizon)
        list = list.filter { $0.at >= floor }.suffix(Self.maxOwed)
        sourceDeletions = list.isEmpty ? nil : list
    }
}

/// One cursor per account in `UserDefaults`, the account id hashed into the
/// key (the `ClinicalLabRecordCursorStore` pattern).
struct NutritionMealCursorStore: Sendable {
    static let keyPrefix = "hl.nutrition.meals.cursor.v1."

    private nonisolated(unsafe) let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func ownerToken(_ owner: String) -> String {
        SHA256.hash(data: Data(owner.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func key(owner: String) -> String {
        keyPrefix + ownerToken(owner)
    }

    func load(owner: String) -> NutritionMealCursor {
        guard let data = defaults.data(forKey: Self.key(owner: owner)),
              let cursor = try? JSONDecoder().decode(NutritionMealCursor.self, from: data) else { return NutritionMealCursor() }
        return cursor
    }

    func save(_ cursor: NutritionMealCursor, owner: String) {
        var bounded = cursor
        bounded.resend = Array(cursor.resend.suffix(NutritionMealCursor.maxOwed))
        bounded.pendingDeletes = Array(cursor.pendingDeletes.suffix(NutritionMealCursor.maxOwed))
        guard let data = try? JSONEncoder().encode(bounded) else { return }
        defaults.set(data, forKey: Self.key(owner: owner))
    }

    func clear(owner: String) {
        defaults.removeObject(forKey: Self.key(owner: owner))
    }

    /// The cursor under `key` came from another phone, whose Apple Health it
    /// points into.
    func startOnThisDevice(key: String, now: Date) {
        guard let data = defaults.data(forKey: key), var cursor = try? JSONDecoder().decode(NutritionMealCursor.self, from: data) else {
            defaults.removeObject(forKey: key)
            return
        }
        cursor.readAgain()
        cursor.since = now
        cursor.restoredAt = now
        guard let reset = try? JSONEncoder().encode(cursor) else { return defaults.removeObject(forKey: key) }
        defaults.set(reset, forKey: key)
    }

    /// After a data reset the server has no meal: read from the beginning.
    /// `true` when this call did it, so the caller drops its index as well.
    func startOverAfterDataReset(owner: String) -> Bool {
        guard let reset = HealthDataResetResync.owed(by: .nutritionMeals, ownerID: owner, defaults: defaults) else { return false }
        clear(owner: owner)
        reset.settle()
        return true
    }
}

/// The loose-meal index per account, as a file: it holds sample UUIDs for
/// up to 90 days and is too large for `UserDefaults`.
struct LooseMealIndexStore: Sendable {
    let directory: URL

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NutritionMeals", isDirectory: true)
    }

    private func url(owner: String) -> URL {
        directory.appendingPathComponent("loose-" + NutritionMealCursorStore.ownerToken(owner) + ".json")
    }

    func load(owner: String) -> LooseMealIndex {
        guard let data = try? Data(contentsOf: url(owner: owner)),
              let index = try? JSONDecoder().decode(LooseMealIndex.self, from: data) else { return LooseMealIndex() }
        return index
    }

    func save(_ index: LooseMealIndex, owner: String) {
        guard let data = try? JSONEncoder().encode(index) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url(owner: owner), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func clear(owner: String) {
        try? FileManager.default.removeItem(at: url(owner: owner))
    }
}
