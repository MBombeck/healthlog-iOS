import Foundation

/// The HealthKit half of the meal sync, behind a protocol so the importer is
/// tested without HealthKit.
protocol NutritionMealReading: Sendable {
    /// Food correlations added after `anchor` (an archived `HKQueryAnchor`,
    /// `nil` for the first read) and the UUIDs of those deleted.
    func correlationChanges(after anchor: Data?, limit: Int) async throws -> FoodCorrelationPage
    /// The food correlations with these UUIDs that still exist.
    func correlations(withIDs ids: [UUID]) async throws -> [FoodCorrelationRecord]
    /// Dietary samples in no correlation, starting at or after `since`,
    /// added after `anchor`, and the UUIDs of dietary samples deleted.
    func looseChanges(after anchor: Data?, since: Date, limit: Int) async throws -> LooseSamplePage
    /// Every dietary sample in no correlation that lies within `from...to`.
    func looseSamples(from: Date, to: Date) async throws -> [DietaryMealSample]
}

struct FoodCorrelationPage: Sendable, Equatable {
    let correlations: [FoodCorrelationRecord]
    let deleted: [UUID]
    let anchor: Data?
    /// Objects HealthKit handed back, added and deleted: only this count says
    /// whether the page was the last one.
    let read: Int
}

struct LooseSamplePage: Sendable, Equatable {
    let samples: [DietaryMealSample]
    let deleted: [UUID]
    let anchor: Data?
    let read: Int
}

/// Posts one wire body to `POST /api/nutrition/meals/batch`.
protocol NutritionMealUploading: Sendable {
    func upload(_ body: Data) async throws -> MealBatchResponse
}

struct NutritionMealAPIUploader: NutritionMealUploading {
    static let path = "/api/nutrition/meals/batch"

    let api: any APIClientProtocol

    func upload(_ body: Data) async throws -> MealBatchResponse {
        // A meal carries its own identity and a re-post of the same meal
        // answers `unchanged`, so no idempotency key: a resend of
        // `upsert_failed` must never meet a cached answer.
        try await api.send(APIRequest(method: .post, path: Self.path, body: body))
    }
}

/// What one pass did.
enum NutritionMealPassResult: Equatable, Sendable {
    /// Gate closed, no account, or the server switched the module off.
    case off
    case completed(MealBatchOutcome)
    /// Stopped on a call that may succeed later; the cursor held.
    case held(MealBatchOutcome)
}

/// Reads meals from Apple Health and sends them to the server.
///
/// Correlations and loose samples each have their own anchor. A page is read
/// after its anchor, sent in calls of up to 500 items, and the new anchor is
/// kept once every call of the page was answered. `upsert_failed` and meals
/// the answer left out go on a resend list the next pass sends first; a call
/// that got no answer stops the pass and keeps anchors and lists.
actor NutritionMealImporter {
    private let reader: any NutritionMealReading
    private let uploader: any NutritionMealUploading
    private let cursors: NutritionMealCursorStore
    private let looseIndexes: LooseMealIndexStore
    /// Module on, server key listed, Apple Health answered: read per pass.
    private let isEnabled: @Sendable () async -> Bool
    /// The account the pass works for, read again before every commit.
    private let owner: @Sendable () -> String?
    private let now: @Sendable () -> Date
    private var isRunning = false

    /// Pages per anchor and pass; a page is at most 500 objects.
    static let pagesPerPass = 5
    static let pageSize = 500
    /// The first pass reads loose samples this far back, like the day totals.
    static let looseBackfill: TimeInterval = 30 * 24 * 3600
    /// Loose meals this recent are read again on every pass, so a meal that
    /// lost samples is corrected even when HealthKit reports no deletion. A
    /// meal that lost all of them is not: without a reported deletion that is
    /// also what a withdrawn permission looks like (``rebuild``).
    static let looseRecheckWindow: TimeInterval = 48 * 3600

    init(
        reader: any NutritionMealReading,
        uploader: any NutritionMealUploading,
        cursors: NutritionMealCursorStore = NutritionMealCursorStore(),
        looseIndexes: LooseMealIndexStore = LooseMealIndexStore(),
        isEnabled: @escaping @Sendable () async -> Bool,
        owner: @escaping @Sendable () -> String?,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.reader = reader
        self.uploader = uploader
        self.cursors = cursors
        self.looseIndexes = looseIndexes
        self.isEnabled = isEnabled
        self.owner = owner
        self.now = now
    }

    /// One bounded pass. A second caller while one runs gets `.off`.
    func sync(pages: Int = NutritionMealImporter.pagesPerPass) async -> NutritionMealPassResult {
        guard !isRunning, await isEnabled(), let account = owner() else { return .off }
        isRunning = true
        defer { isRunning = false }
        var state = PassState(
            cursor: cursors.load(owner: account),
            index: looseIndexes.load(owner: account),
            account: account
        )
        let start = now()
        if state.cursor.since == nil { state.cursor.since = start.addingTimeInterval(-Self.looseBackfill) }
        defer {
            if owner() == account {
                state.cursor.lastPass = start
                state.cursor.lastSent = state.sent
                cursors.save(state.cursor, owner: account)
            }
        }

        for step in [Step.owed, .correlations, .loose, .recheck] {
            guard !Task.isCancelled else { return .held(state.total) }
            switch await run(step, pages: max(1, pages), state: &state) {
            case .done: continue
            case .held: return .held(state.total)
            case .stopped: return .off
            }
        }
        return .completed(state.total)
    }

    // MARK: - Steps

    private enum Step { case owed, correlations, loose, recheck }

    private struct PassState {
        var cursor: NutritionMealCursor
        var index: LooseMealIndex
        let account: String
        var total = MealBatchOutcome()
        var sent = 0
    }

    private enum StepResult { case done, held, stopped }

    private func run(_ step: Step, pages: Int, state: inout PassState) async -> StepResult {
        switch step {
        case .owed: await sendOwed(&state)
        case .correlations: await readCorrelations(pages: pages, state: &state)
        case .loose: await readLoose(pages: pages, state: &state)
        case .recheck: await recheckRecentLoose(&state)
        }
    }

    /// The meals owed a resend and the deletes owed an answer go first.
    private func sendOwed(_ state: inout PassState) async -> StepResult {
        let owedMeals = state.cursor.resend
        let owedDeletes = state.cursor.pendingDeletes
        guard !owedMeals.isEmpty || !owedDeletes.isEmpty else { return .done }
        var items: [MealBatchItem] = []
        let correlationIDs = owedMeals.compactMap(UUID.init(uuidString:))
        if !correlationIDs.isEmpty {
            guard let found = try? await reader.correlations(withIDs: correlationIDs) else { return .held }
            items += found.compactMap(NutritionMealMapping.meal(from:)).map(MealBatchItem.meal)
        }
        var index = state.index
        let looseKeys = Set(owedMeals.filter { $0.hasPrefix("hkg:") }.compactMap { state.index.entries[$0]?.key })
        guard let looseItems = await rebuild(looseKeys, index: &index) else { return .held }
        items += looseItems
        // A meal owed a resend that reads empty just now stays owed: the
        // samples may only be out of reach, and nothing else sends it again.
        let answeredKeys = Set(looseItems.map(\.externalId))
        let unread = looseKeys.map(\.externalId).filter { !answeredKeys.contains($0) }
        items += owedDeletes.map(MealBatchItem.delete)
        let result = await send(items, account: state.account)
        guard case let .answered(outcome) = result else { return result == .stopped ? .stopped : .held }
        state.total.add(outcome)
        state.sent += items.count
        state.cursor.resend = Self.merged(outcome.resend, unread)
        state.cursor.pendingDeletes = outcome.pendingDeletes
        state.index = index
        looseIndexes.save(index, owner: state.account)
        return .done
    }

    private func readCorrelations(pages: Int, state: inout PassState) async -> StepResult {
        for _ in 0 ..< pages {
            guard let page = try? await reader.correlationChanges(after: state.cursor.correlationAnchor, limit: Self.pageSize) else {
                return .held
            }
            let items = page.correlations.compactMap(NutritionMealMapping.meal(from:)).map(MealBatchItem.meal)
                + page.deleted.map { MealBatchItem.delete($0.uuidString) }
            let committed = await commit(items, state: &state)
            guard committed == .done else { return committed }
            if HealthReadProof.keepsAnchor(read: page.read, deleted: page.deleted.count, isFirst: state.cursor.correlationAnchor == nil) {
                state.cursor.correlationAnchor = page.anchor ?? state.cursor.correlationAnchor
            }
            if page.read < Self.pageSize { break }
        }
        return .done
    }

    private func readLoose(pages: Int, state: inout PassState) async -> StepResult {
        let since = state.cursor.since ?? now().addingTimeInterval(-Self.looseBackfill)
        for _ in 0 ..< pages {
            guard let page = try? await reader.looseChanges(after: state.cursor.looseAnchor, since: since, limit: Self.pageSize) else {
                return .held
            }
            let keys = Set(page.samples.map(LooseMealKey.init)).union(state.index.keys(holding: page.deleted))
            var index = state.index
            let deletable = state.index.keys(holding: page.deleted)
            guard let items = await rebuild(keys, deletable: deletable, index: &index) else { return .held }
            let committed = await commit(items, state: &state)
            guard committed == .done else { return committed }
            if HealthReadProof.keepsAnchor(read: page.read, deleted: page.deleted.count, isFirst: state.cursor.looseAnchor == nil) {
                state.cursor.looseAnchor = page.anchor ?? state.cursor.looseAnchor
            }
            index.prune(now: now())
            state.index = index
            looseIndexes.save(index, owner: state.account)
            if page.read < Self.pageSize { break }
        }
        return .done
    }

    /// The loose meals of the last two days, read again: a meal that shrank is
    /// corrected even if HealthKit never reported the deletion.
    private func recheckRecentLoose(_ state: inout PassState) async -> StepResult {
        let keys = state.index.keys(since: now().addingTimeInterval(-Self.looseRecheckWindow))
        guard !keys.isEmpty else { return .done }
        var index = state.index
        guard let rebuilt = await rebuild(keys, index: &index) else { return .held }
        // Only what changed goes out: a meal whose samples are the same is
        // not sent again.
        let before = state.index
        let changed = rebuilt.filter { item in
            guard case let .meal(meal) = item else { return true }
            return before.entries[meal.externalId]?.members != index.entries[meal.externalId]?.members
        }
        let committed = await commit(changed, state: &state)
        guard committed == .done else { return committed }
        state.index = index
        looseIndexes.save(index, owner: state.account)
        return .done
    }

    /// Reads the loose samples of `keys` again and answers what to send: the
    /// meal of each group that is still one, a delete for each meal sent
    /// before that is none any more. `nil` when HealthKit could not be read.
    ///
    /// `deletable`: the meals HealthKit reported a deleted sample of. Only they
    /// can be deleted. An empty read alone proves nothing, because HealthKit
    /// answers a withdrawn permission the same way, and the server never takes
    /// a deleted meal's id again.
    private func rebuild(
        _ keys: Set<LooseMealKey>,
        deletable: Set<LooseMealKey> = [],
        index: inout LooseMealIndex
    ) async -> [MealBatchItem]? {
        guard let from = keys.map(\.start).min(), let to = keys.map(\.end).max() else { return [] }
        guard let samples = try? await reader.looseSamples(from: from, to: to) else { return nil }
        let groups = NutritionMealGrouping.groups(samples)
        var items: [MealBatchItem] = []
        for key in keys.sorted(by: { $0.start < $1.start }) {
            let members = groups[key] ?? []
            let known = index.contains(key)
            // A deleted id stays deleted on the server (`skipped deleted`
            // from then on), so a meal already sent is deleted only once its
            // group is empty; a smaller group goes out as an update under the
            // same id, whatever is left of it (contract #208, 01.12.).
            if let meal = NutritionMealGrouping.meal(key: key, samples: members, alreadySent: known) {
                items.append(.meal(meal))
                index.remember(key, members: members.map(\.id))
            } else if known, members.isEmpty, deletable.contains(key) {
                items.append(.delete(key.externalId))
                index.forget(key)
            }
        }
        return items
    }

    /// Sends one page's items and folds the answer into the cursor lists.
    private func commit(_ items: [MealBatchItem], state: inout PassState) async -> StepResult {
        let result = await send(items, account: state.account)
        guard case let .answered(outcome) = result else { return result == .stopped ? .stopped : .held }
        let resend = Self.merged(state.cursor.resend, outcome.resend)
        let pending = Self.merged(state.cursor.pendingDeletes, outcome.pendingDeletes)
        // Past the bound the page is not taken: it comes again instead of
        // being cut off the list.
        guard resend.count <= NutritionMealCursor.maxOwed, pending.count <= NutritionMealCursor.maxOwed else { return .held }
        state.total.add(outcome)
        state.sent += items.count
        state.cursor.resend = resend
        state.cursor.pendingDeletes = pending
        return .done
    }

    static func merged(_ list: [String], _ more: [String]) -> [String] {
        var seen = Set<String>()
        return (list + more).filter { seen.insert($0).inserted }
    }

    // MARK: - Wire

    private enum SendResult: Equatable {
        case answered(MealBatchOutcome)
        case held
        case stopped
    }

    private func send(_ items: [MealBatchItem], account: String) async -> SendResult {
        var outcome = MealBatchOutcome()
        for batch in NutritionMealBatching.batches(items) {
            let result = await sendCall(batch, account: account)
            guard case let .answered(answered) = result else { return result }
            outcome.add(answered)
        }
        return .answered(outcome)
    }

    /// One call. A refused call of several items is halved and each half sent
    /// alone, so one bad meal costs only itself.
    private func sendCall(_ batch: [MealBatchItem], account: String) async -> SendResult {
        guard owner() == account else { return .held }
        do {
            let response = try await uploader.upload(NutritionMealBatching.body(for: batch))
            guard owner() == account else { return .held }
            return .answered(.classify(response, batch: batch))
        } catch {
            switch MealCallFailure.of(error) {
            case .moduleDisabled:
                return .stopped
            case .hold:
                return .held
            case .refused:
                guard batch.count > 1 else {
                    var dropped = MealBatchOutcome()
                    dropped.skipped = 1
                    return .answered(dropped)
                }
                let middle = batch.count / 2
                let first = await sendCall(Array(batch[..<middle]), account: account)
                guard case let .answered(head) = first else { return first }
                let second = await sendCall(Array(batch[middle...]), account: account)
                guard case let .answered(tail) = second else { return second }
                var both = head
                both.add(tail)
                return .answered(both)
            }
        }
    }
}

extension NutritionMealPassResult {
    /// The orchestrator's word for this pass.
    func capabilityResult(_ capability: HealthSyncCapability) -> HealthSyncCapabilityResult {
        switch self {
        case .off:
            .disabled(capability)
        case let .completed(outcome):
            .succeeded(
                capability,
                submitted: outcome.settled + outcome.resend.count + outcome.pendingDeletes.count,
                settled: outcome.settled
            )
        case let .held(outcome):
            HealthSyncCapabilityResult(
                capability: capability,
                disposition: .deferred,
                itemsSettled: outcome.settled,
                itemsHeld: outcome.resend.count + outcome.pendingDeletes.count,
                failure: .transport
            )
        }
    }
}

extension AppContainer {
    /// Builds the meal importer for this device: none where the app does not
    /// read Apple Health or the build has no HealthKit. A pass runs only with
    /// the `nutrients` module on, a server that lists `nutrition.meals`, a
    /// signed-in account and an answered Apple Health sheet.
    static func makeNutritionMealImporter(
        api: any APIClientProtocol,
        keychain: KeychainStoring,
        moduleGate: ModuleGate,
        readsHealthKit: Bool
    ) -> NutritionMealImporter? {
        #if canImport(HealthKit)
            guard readsHealthKit else { return nil }
            return NutritionMealImporter(
                reader: NutritionMealReader(),
                uploader: NutritionMealAPIUploader(api: api),
                isEnabled: { [moduleGate] in
                    guard NutritionMealsGate.serverTakesMeals(),
                          HealthKitReadPermission.isGranted(keychain: keychain) else { return false }
                    return await MainActor.run { moduleGate.isEnabled(.nutrients) }
                },
                owner: {
                    guard keychain.getString(forKey: KeychainKey.authToken)?.isEmpty == false else { return nil }
                    return keychain.getString(forKey: KeychainKey.userID)
                }
            )
        #else
            _ = api
            _ = keychain
            _ = moduleGate
            _ = readsHealthKit
            return nil
        #endif
    }
}
