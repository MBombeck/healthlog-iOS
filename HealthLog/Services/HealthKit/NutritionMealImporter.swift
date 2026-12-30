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
/// that got no answer stops the pass and keeps anchors and lists. So does a
/// page of which the server stored nothing (``NutritionMealCursor/holds(_:)``).
actor NutritionMealImporter {
    private let reader: any NutritionMealReading
    private let uploader: any NutritionMealUploading
    private let cursors: NutritionMealCursorStore
    private let looseIndexes: LooseMealIndexStore
    private let ledger: DayTotalLedger
    /// Module on, server key listed, Apple Health answered: read per pass.
    private let isEnabled: @Sendable () async -> Bool
    private let serverReopens: @Sendable () -> Bool
    private let serverKeepsStates: @Sendable () -> Bool
    /// The account the pass works for, read again before every commit.
    private let owner: @Sendable () -> String?
    private let now: @Sendable () -> Date
    private var isRunning = false
    /// Set for a pass that splits on although both halves failed: the calls it
    /// has left for that.
    private var splitBudget: Int?
    static let maxSplitCalls = 60

    /// Pages per anchor and pass; a page is at most 500 objects.
    static let pagesPerPass = 5
    static let pageSize = 500
    /// The first pass reads loose samples this far back, like the day totals.
    static let looseBackfill: TimeInterval = 30 * 24 * 3600
    /// Loose meals this recent are read again on every pass, so samples that
    /// become readable later still reach their meal. One that shows less is left
    /// alone: without a reported deletion that is what a withdrawn permission
    /// looks like (``rebuild``).
    static let looseRecheckWindow: TimeInterval = 48 * 3600

    init(
        reader: any NutritionMealReading,
        uploader: any NutritionMealUploading,
        cursors: NutritionMealCursorStore = NutritionMealCursorStore(),
        looseIndexes: LooseMealIndexStore = LooseMealIndexStore(),
        ledger: DayTotalLedger = .shared,
        isEnabled: @escaping @Sendable () async -> Bool,
        serverReopens: @escaping @Sendable () -> Bool = { NutritionMealReturns.serverReopens() },
        serverKeepsStates: @escaping @Sendable () -> Bool = { NutritionMealStates.isSent() },
        owner: @escaping @Sendable () -> String?,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.reader = reader
        self.uploader = uploader
        self.cursors = cursors
        self.looseIndexes = looseIndexes
        self.ledger = ledger
        self.isEnabled = isEnabled
        self.serverReopens = serverReopens
        self.serverKeepsStates = serverKeepsStates
        self.owner = owner
        self.now = now
    }

    /// One bounded pass. A second caller while one runs gets `.off`.
    func sync(pages: Int = NutritionMealImporter.pagesPerPass) async -> NutritionMealPassResult {
        guard !isRunning, await isEnabled(), let account = owner() else { return .off }
        isRunning = true
        defer { isRunning = false }
        if cursors.startOverAfterDataReset(owner: account) {
            looseIndexes.clear(owner: account)
            ledger.forget(ownerID: account, families: [.meals])
        }
        var state = PassState(
            cursor: cursors.load(owner: account),
            index: looseIndexes.load(owner: account),
            account: account
        )
        let start = now()
        if state.cursor.restoredAt != nil, serverKeepsStates() { state.cursor.readAgain() }
        if state.cursor.since == nil { state.cursor.since = start.addingTimeInterval(-Self.looseBackfill) }
        defer {
            if owner() == account {
                state.cursor.lastPass = start
                state.cursor.lastSent = state.sent
                cursors.save(state.cursor, owner: account)
            }
        }

        for step in [Step.owed, .correlations, .loose, .recheck, .returned] {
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

    private enum Step { case owed, correlations, loose, recheck, returned }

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
        case .returned: await sendReturned(&state)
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
            let floor = state.cursor.restoredAt ?? .distantPast
            items += found.filter { $0.start >= floor }.compactMap(NutritionMealMapping.meal(from:)).map(MealBatchItem.meal)
        }
        var index = state.index
        let looseKeys = Set(owedMeals.filter { $0.hasPrefix(LooseMealKey.idPrefix) }.compactMap { state.index.entries[$0]?.key })
        guard let loose = await rebuild(looseKeys, notBefore: state.cursor.restoredAt, index: &index) else { return .held }
        items += loose.items
        // A meal owed a resend that does not read whole just now stays owed: the
        // samples may only be out of reach, and nothing else sends it again. A
        // correlation leaves the list once its deletion is reported.
        let settled = Set(items.map(\.externalId)).union(owedDeletes)
        let unread = (looseKeys.map(\.externalId) + correlationIDs.map(\.uuidString)).filter { !settled.contains($0) }
        items += owedDeletes.map(MealBatchItem.delete)
        splitBudget = state.cursor.splitsResends ? Self.maxSplitCalls : nil
        defer { splitBudget = nil }
        let result = await send(items, account: state.account)
        guard case let .answered(outcome) = result else { return result == .stopped ? .stopped : .held }
        state.cursor.noteResend(outcome)
        state.total.add(outcome)
        state.sent += items.count
        noteDeletions(items, outcome: outcome, state: &state)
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
            let floor = state.cursor.restoredAt ?? .distantPast
            let items = page.correlations.filter { $0.start >= floor }.compactMap(NutritionMealMapping.meal(from:)).map(MealBatchItem.meal)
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
            let gone = Set(page.deleted)
            guard let rebuilt = await rebuild(keys, gone: gone, notBefore: state.cursor.restoredAt, index: &index) else { return .held }
            noteOffered(rebuilt.items, index: index, state: state)
            let committed = await commit(rebuilt.items, gone: gone, state: &state)
            guard committed == .done else { return committed }
            state.cursor.wait(for: rebuilt.withheld)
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

    /// Writes down which samples a meal goes out with for the first time, before
    /// it does. Should the answer get lost, a later deletion still finds it.
    private func noteOffered(_ items: [MealBatchItem], index: LooseMealIndex, state: PassState) {
        let new = items.map(\.externalId).filter { state.index.entries[$0] == nil && index.entries[$0] != nil }
        guard !new.isEmpty else { return }
        var offered = state.index
        for id in new {
            offered.entries[id] = index.entries[id]
        }
        looseIndexes.save(offered, owner: state.account)
    }

    /// The loose meals of the last two days, read again: samples HealthKit did
    /// not report as new, because the permission for them came later, and meals
    /// whose state this phone never got.
    private func recheckRecentLoose(_ state: inout PassState) async -> StepResult {
        let keys = state.index.keys(since: now().addingTimeInterval(-Self.looseRecheckWindow))
        guard !keys.isEmpty else { return .done }
        var index = state.index
        guard let rebuilt = await rebuild(keys, notBefore: state.cursor.restoredAt, index: &index) else { return .held }
        // Otherwise a meal whose samples are the same is not sent again.
        let before = state.index
        let states = states(of: state.account)
        let changed = rebuilt.items.filter { item in
            guard case let .meal(meal) = item else { return true }
            return before.entries[meal.externalId]?.members != index.entries[meal.externalId]?.members || states.isUnasked(meal)
        }
        let committed = await commit(changed, state: &state)
        guard committed == .done else { return committed }
        state.index = index
        looseIndexes.save(index, owner: state.account)
        return .done
    }

    /// The meals this app deleted and Apple Health shows again: a sample that
    /// synced back, or a permission given back. HealthKit reports neither as
    /// new, so they are looked for by id, on the phone alone; only what is there
    /// goes out, and once the server has it the note is gone.
    private func sendReturned(_ state: inout PassState) async -> StepResult {
        guard serverReopens() else { return .done }
        let owedDeletes = Set(state.cursor.pendingDeletes)
        let gone = (state.cursor.sourceDeletions ?? []).filter { !owedDeletes.contains($0.externalId) }
        let correlationIDs = gone.filter { $0.key == nil }.compactMap { UUID(uuidString: $0.externalId) }
        var items: [MealBatchItem] = []
        if !correlationIDs.isEmpty {
            guard let found = try? await reader.correlations(withIDs: correlationIDs) else { return .held }
            items = found.compactMap(NutritionMealMapping.meal(from:)).map(MealBatchItem.meal)
        }
        var index = state.index
        let hidden = Dictionary(gone.map { ($0.externalId, $0.hidden) }, uniquingKeysWith: { first, _ in first })
        for run in NutritionMealReturns.runs(Set(gone.compactMap(\.key))) {
            var rebuilt = state.index
            guard let found = await rebuild(run, index: &rebuilt) else { return .held }
            for item in found.items {
                let entry = rebuilt.entries[item.externalId]
                guard let entry, hidden[item.externalId, default: []].isSubset(of: entry.memberIDs) else { continue }
                index.entries[item.externalId] = entry
                items.append(item)
            }
        }
        let committed = await commit(items, state: &state)
        guard committed == .done else { return committed }
        state.index = index
        looseIndexes.save(index, owner: state.account)
        return .done
    }

    private func noteDeletions(_ items: [MealBatchItem], gone: Set<UUID> = [], outcome: MealBatchOutcome, state: inout PassState) {
        state.cursor.noteDeletions(items, gone: gone, outcome: outcome, index: state.index, serverReopens: serverReopens(), now: now())
    }

    /// Sends one page's items and folds the answer into the cursor lists.
    private func commit(_ items: [MealBatchItem], gone: Set<UUID> = [], state: inout PassState) async -> StepResult {
        let result = await send(items, account: state.account)
        guard case let .answered(outcome) = result else { return result == .stopped ? .stopped : .held }
        guard !state.cursor.holds(outcome) else {
            state.total.add(outcome)
            // The deletions of the call did arrive.
            noteDeletions(items, gone: gone, outcome: outcome, state: &state)
            return .held
        }
        let deleted = Set(items.compactMap(\.deletedID))
        let resend = Self.merged(state.cursor.resend.filter { !deleted.contains($0) }, outcome.resend)
        let pending = Self.merged(state.cursor.pendingDeletes, outcome.pendingDeletes)
        // Past the bound the page is not taken: it comes again instead of
        // being cut off the list.
        guard resend.count <= NutritionMealCursor.maxOwed, pending.count <= NutritionMealCursor.maxOwed else { return .held }
        state.total.add(outcome)
        state.sent += items.count
        noteDeletions(items, gone: gone, outcome: outcome, state: &state)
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

    private func states(of account: String) -> NutritionMealStates {
        NutritionMealStates(ledger: ledger, ownerID: account, isSent: serverKeepsStates(), now: now())
    }

    private func send(_ items: [MealBatchItem], account: String) async -> SendResult {
        // Only its answer tells what stands there, so an unanswered body goes
        // out again before a different one. While it fails, its meal waits.
        let earlier = await sendBatches(states(of: account).unanswered(before: items), account: account)
        guard case let .answered(before) = earlier else { return earlier }
        let waiting = Set(before.resend)
        let result = await sendBatches(items.filter { !waiting.contains($0.externalId) }, account: account)
        guard case var .answered(outcome) = result else { return result }
        outcome.resend += before.resend
        return .answered(outcome)
    }

    private func sendBatches(_ items: [MealBatchItem], account: String) async -> SendResult {
        var outcome = MealBatchOutcome()
        for batch in NutritionMealBatching.batches(items) {
            let result = await isolateFailure(of: batch, sendCall(batch, account: account), account: account)
            guard case let .answered(answered) = result else { return result }
            outcome.add(answered)
        }
        return .answered(outcome)
    }

    /// A server that cannot write one meal of a call stores none of them
    /// (1.51.0). So a call that failed whole is halved, and halved again as long
    /// as one half gets through. When both fail it is the server, and it stops,
    /// unless this pass may look closer (``splitBudget``).
    private func isolateFailure(of batch: [MealBatchItem], _ result: SendResult, account: String) async -> SendResult {
        guard case var .answered(outcome) = result, outcome.failedWhole, outcome.resend.count > 1,
              splitBudget.map({ $0 > 0 }) ?? true else { return result }
        let failed = Set(outcome.resend)
        let meals = batch.filter { $0.deletedID == nil && failed.contains($0.externalId) }
        let halves = [Array(meals[..<(meals.count / 2)]), Array(meals[(meals.count / 2)...])]
        let first = await sendCall(halves[0], account: account)
        guard case let .answered(head) = first else { return first }
        let second = await sendCall(halves[1], account: account)
        guard case let .answered(tail) = second else { return second }
        splitBudget = splitBudget.map { $0 - 2 }
        guard !(head.failedWhole && tail.failedWhole) || splitBudget != nil else { return result }
        outcome.resend = []
        for (half, answer) in [(halves[0], first), (halves[1], second)] {
            let isolated = await isolateFailure(of: half, answer, account: account)
            guard case let .answered(part) = isolated else { return isolated }
            outcome.add(part)
        }
        return .answered(outcome)
    }

    /// One call. A refused call of several items is halved and each half sent
    /// alone, so one bad meal costs only itself.
    private func sendCall(_ items: [MealBatchItem], account: String) async -> SendResult {
        guard owner() == account else { return .held }
        let states = states(of: account)
        let batch = states.stamped(items)
        do {
            let body = try NutritionMealBatching.body(for: batch)
            states.open(batch)
            let response = try await uploader.upload(body)
            guard owner() == account else { return .held }
            let outcome = MealBatchOutcome.classify(response, batch: batch)
            states.settle(batch, outcome)
            return .answered(outcome)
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
                    states.settle(batch, dropped)
                    return .answered(dropped)
                }
                let middle = batch.count / 2
                let first = await sendCall(Array(items[..<middle]), account: account)
                guard case let .answered(head) = first else { return first }
                let second = await sendCall(Array(items[middle...]), account: account)
                guard case let .answered(tail) = second else { return second }
                var both = head
                both.add(tail)
                return .answered(both)
            }
        }
    }
}

private extension NutritionMealImporter {
    struct Rebuilt {
        var items: [MealBatchItem] = []
        /// Meals Apple Health shows only in part right now.
        var withheld: [String] = []
    }

    /// Reads the loose samples of `keys` again and answers what to send: the
    /// meal of each group that is still one, a delete for each meal sent
    /// before that is none any more. `nil` when HealthKit could not be read.
    ///
    /// `gone`: the samples HealthKit reported deleted. Only they count as
    /// deleted. A sample that merely does not show proves nothing, because
    /// HealthKit answers a withdrawn permission and a phone that still fills up
    /// the same way. A meal that shows only a part is therefore withheld, and
    /// one that shows nothing is deleted only when a deletion was reported: a
    /// server before 1.51.0 never takes a deleted meal's id again.
    ///
    /// `notBefore`: older meals are withheld (``NutritionMealCursor/restoredAt``).
    func rebuild(
        _ keys: Set<LooseMealKey>,
        gone: Set<UUID> = [],
        notBefore: Date? = nil,
        index: inout LooseMealIndex
    ) async -> Rebuilt? {
        guard let from = keys.map(\.start).min(), let to = keys.map(\.end).max() else { return Rebuilt() }
        guard let samples = try? await reader.looseSamples(from: from, to: to) else { return nil }
        let groups = NutritionMealGrouping.groups(samples)
        let deletable = index.keys(holding: Array(gone))
        var rebuilt = Rebuilt()
        for key in keys.sorted(by: { $0.start < $1.start }) {
            let members = groups[key] ?? []
            let known = index.contains(key)
            index.drop(gone, from: key)
            // A meal already sent is deleted only once its group is empty; a
            // smaller group goes out as an update under the same id, whatever is
            // left of it (contract #208, 01.12.).
            let isWithheld = key.start < notBefore ?? .distantPast
            if isWithheld || !members.isEmpty && index.hides(key, from: members.map(\.id)) {
                rebuilt.withheld.append(key.externalId)
            } else if var meal = NutritionMealGrouping.meal(key: key, samples: members, alreadySent: known) {
                // Without a record of its samples nothing proves this is all.
                if !known { meal.replaces = .unknown }
                rebuilt.items.append(.meal(meal))
                index.remember(key, members: members.map(\.id))
            } else if known, members.isEmpty, deletable.contains(key) || index.isEmptied(key) {
                rebuilt.items.append(.delete(key.externalId))
                index.forget(key)
            }
        }
        return rebuilt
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
