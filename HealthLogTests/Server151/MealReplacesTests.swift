import Foundation
@testable import HealthLog
import Synchronization
import Testing

/// The server's side of the meal rule (`meals/state.ts`, `meals/write.ts`): a
/// meal loses something only to a device that names its state, and a call is
/// stored whole or not at all.
final class MealStateServer: NutritionMealUploading, Sendable {
    struct State {
        /// By account and external id: the amounts by nutrient.
        var meals: [String: [String: Double]] = [:]
        /// Every meal received: its id, its nutrients and what it `replaces`.
        var received: [(id: String, line: String)] = []
        var calls = 0
        var knowsReplaces = true
        var losesAnswer = false
        var cannotWrite = false
        /// Ids the person deleted in HealthLog.
        var deletedInHealthLog: Set<String> = []
        /// Ids no write ever takes.
        var poison: Set<String> = []
    }

    let state = Mutex(State())
    let account: String

    init(account: String = "account-a") {
        self.account = account
    }

    func set(_ change: @Sendable (inout State) -> Void) {
        state.withLock { change(&$0) }
    }

    func meal(_ id: String) -> [String: Double]? {
        state.withLock { $0.meals[id] }
    }

    func received(_ id: String) -> [String] {
        state.withLock { $0.received.filter { $0.id == id }.map(\.line) }
    }

    var calls: Int {
        state.withLock { $0.calls }
    }

    private static func name(_ id: String, _ amounts: [String: Double]) -> String {
        "\(id.suffix(6)) " + amounts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
    }

    func upload(_ body: Data) async throws -> MealBatchResponse {
        let request = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let entries = request["meals"] as? [[String: Any]] ?? []
        let answer = state.withLock { state -> MealBatchResponse in
            state.calls += 1
            let deletes = (request["deletes"] as? [String] ?? []).enumerated().map { index, id in
                MealBatchResponse.DeleteResult(index: index, status: state.meals.removeValue(forKey: id) == nil ? "not_found" : "deleted")
            }
            for entry in entries {
                state.received.append(Self.line(entry))
            }
            let ids = entries.compactMap { $0["externalId"] as? String }
            guard !state.cannotWrite, state.poison.isDisjoint(with: ids) else {
                return MealBatchResponse(
                    meals: ids.indices.map { .init(index: $0, status: "skipped", id: nil, reason: "upsert_failed") }, deletes: deletes
                )
            }
            let results = entries.enumerated().map { Self.write($1, index: $0, state: &state) }
            return MealBatchResponse(meals: results, deletes: deletes)
        }
        if state.withLock({ $0.losesAnswer }) { throw HLError.offline }
        return answer
    }

    private static func amounts(_ entry: [String: Any]) -> [String: Double] {
        (entry["nutrients"] as? [String: [String: Any]] ?? [:]).compactMapValues { $0["amount"] as? Double }
    }

    private static func line(_ entry: [String: Any]) -> (id: String, line: String) {
        let claim = switch entry["replaces"] {
        case nil: "absent"
        case is NSNull: "null"
        default: "a state"
        }
        return (entry["externalId"] as? String ?? "", amounts(entry).keys.sorted().joined(separator: "+") + " replaces " + claim)
    }

    private static func write(_ entry: [String: Any], index: Int, state: inout State) -> MealBatchResponse.MealResult {
        let id = entry["externalId"] as? String ?? ""
        guard !state.deletedInHealthLog.contains(id) else {
            return .init(index: index, status: "skipped", id: nil, reason: "deleted")
        }
        let new = amounts(entry)
        let old = state.meals[id]
        if state.knowsReplaces, let claim = entry["replaces"], let old, old.contains(where: { (new[$0.key] ?? 0) < $0.value }) {
            let named = claim as? [String] ?? (claim as? String).map { [$0] } ?? []
            guard named.contains(name(id, old)) else {
                return .init(index: index, status: "skipped", id: nil, reason: "would_lose_nutrients")
            }
        }
        state.meals[id] = new
        return .init(
            index: index, status: old == nil ? "inserted" : old == new ? "unchanged" : "updated", id: "cm", reason: nil,
            state: state.knowsReplaces ? name(id, new) : nil
        )
    }
}

/// One phone with its own Apple Health and its own storage.
struct MealPhone {
    let server: MealStateServer
    var reader = MealFakeReader()
    var ledger = DayTotalLedger.onDevice()
    /// What an iCloud backup takes: the cursor and the index.
    var defaults = NutritionMealSyncTests.defaults()
    var directory = FileManager.default.temporaryDirectory.appendingPathComponent("meals-\(UUID().uuidString)")
    var account = "account-a"

    @discardableResult
    func pass() async -> NutritionMealPassResult {
        let keepsStates = server.state.withLock { $0.knowsReplaces }
        return await NutritionMealImporter(
            reader: reader,
            uploader: server,
            cursors: NutritionMealCursorStore(defaults: defaults),
            looseIndexes: LooseMealIndexStore(directory: directory),
            ledger: ledger,
            isEnabled: { true },
            serverReopens: { true },
            serverKeepsStates: { keepsStates },
            owner: { [account] in account },
            now: { NutritionMealSyncTests.noon.addingTimeInterval(3600) }
        ).sync()
    }

    /// Runs a pass and answers how many calls it made.
    func calls() async -> Int {
        let before = server.calls
        await pass()
        return server.calls - before
    }

    var cursor: NutritionMealCursor {
        NutritionMealCursorStore(defaults: defaults).load(owner: account)
    }

    var states: [String] {
        ledger.meals(ownerID: account).values.compactMap(\.state)
    }
}

/// A phone that knows only a part of a meal must not take the rest away; the
/// phone that sent the meal may (server 1.51.0, `nutrition.meal-replaces`).
@Suite("Meals: only the phone that knows a meal's state makes it smaller")
struct MealReplacesTests {
    typealias Fixture = NutritionMealSyncTests

    private let energy = Fixture.sample(.energy, 400)
    private let protein = Fixture.sample(.protein, 25)
    private let fat = Fixture.sample(.fat, 12)
    private var id: String {
        LooseMealKey(energy).externalId
    }

    private static let full = ["energy": 400.0, "fat": 12, "protein": 25]

    /// A phone that sent the full meal and got its state.
    private func phone(_ server: MealStateServer) async -> MealPhone {
        let phone = MealPhone(server: server)
        await phone.reader.addLoose([energy, protein, fat])
        await phone.pass()
        return phone
    }

    @Test("a new iPhone with half a meal says null, is refused once, and may lower the meal after it had it whole")
    func newPhoneHalfMeal() async {
        let server = MealStateServer()
        _ = await phone(server)
        let fresh = MealPhone(server: server)
        await fresh.reader.addLoose([energy])
        #expect(await fresh.calls() == 1)
        #expect(server.received(id).last == "energy replaces null")
        #expect(server.meal(id) == Self.full)
        #expect(await fresh.calls() == 0, "the refusal is final")
        #expect(fresh.cursor.resend.isEmpty && fresh.states.isEmpty)

        await fresh.reader.addLoose([protein, fat])
        await fresh.pass()
        #expect(fresh.states.count == 1, "equal, so the server says the state")
        await fresh.reader.deleteLoose(fat.id)
        await fresh.pass()
        #expect(server.meal(id) == ["energy": 400, "protein": 25])
    }

    @Test("the phone that sent the meal makes it smaller after a real deletion, again and again")
    func samePhoneLowers() async {
        let server = MealStateServer()
        let phone = await phone(server)
        await phone.reader.deleteLoose(fat.id)
        await phone.pass()
        await phone.reader.deleteLoose(protein.id)
        await phone.pass()
        #expect(server.meal(id) == ["energy": 400])
        #expect(server.received(id).suffix(2) == ["energy+protein replaces a state", "energy replaces a state"])
        await phone.reader.deleteLoose(energy.id)
        await phone.pass()
        #expect(server.meal(id) == nil)
        #expect(phone.states.isEmpty, "a deleted meal has no state")
    }

    /// The phone does know the state, so only its own care protects the meal.
    @Test("a permission withdrawn for one nutrient takes nothing out of a meal, on any server", arguments: [true, false])
    func withdrawnNutrient(knowsReplaces: Bool) async {
        let server = MealStateServer()
        server.set { $0.knowsReplaces = knowsReplaces }
        let phone = await phone(server)
        await phone.reader.withdraw([.protein])
        #expect(await phone.calls() == 0)
        // Something else of the meal is really deleted meanwhile: it waits.
        await phone.reader.deleteLoose(fat.id)
        #expect(await phone.calls() == 0)
        #expect(server.meal(id) == Self.full)
        #expect(phone.cursor.resend == [id])

        await phone.reader.withdraw([])
        #expect(await phone.calls() == 1)
        #expect(server.meal(id) == ["energy": 400, "protein": 25])
        #expect(phone.cursor.resend.isEmpty)
        #expect(await phone.calls() == 0)
    }

    @Test("a new iPhone that may not read a nutrient leaves the meal whole")
    func newPhoneWithoutPermission() async {
        let server = MealStateServer()
        _ = await phone(server)
        let fresh = MealPhone(server: server)
        await fresh.reader.addLoose([energy, protein, fat])
        await fresh.reader.withdraw([.protein])
        await fresh.pass()
        #expect(server.received(id).last == "energy+fat replaces null")
        #expect(server.meal(id) == Self.full)
    }

    @Test("an answer got lost, then the meal shrinks: the earlier body goes first and brings the state", arguments: [false, true])
    func lostAnswer(firstEver: Bool) async {
        let server = MealStateServer()
        let phone: MealPhone
        if firstEver {
            phone = MealPhone(server: server)
            await phone.reader.addLoose([energy, protein, fat])
        } else {
            phone = await self.phone(server)
            await phone.reader.deleteLoose(fat.id)
        }
        server.set { $0.losesAnswer = true }
        await phone.pass()
        #expect(server.meal(id)?["protein"] == 25, "stored, but the phone does not know")
        server.set { $0.losesAnswer = false }

        await phone.reader.deleteLoose(protein.id)
        await phone.pass()
        #expect(server.meal(id) == (firstEver ? ["energy": 400, "fat": 12] : ["energy": 400]))
        #expect(phone.ledger.meals(ownerID: "account-a").values.allSatisfy { $0.open == nil && $0.state != nil })
        #expect(await phone.calls() == 0)
    }

    @Test("a lost answer and nothing changed: the meal goes out once more, not twice")
    func lostAnswerSameMeal() async {
        let server = MealStateServer()
        server.set { $0.losesAnswer = true }
        let phone = await phone(server)
        server.set { $0.losesAnswer = false }
        #expect(await phone.calls() == 1)
        #expect(phone.states.count == 1)
    }

    /// The cursor and the index travel in a backup. With `files` the ledger
    /// does too, as in a transfer from phone to phone.
    @Test("a backup of iPhone A on iPhone B with half an Apple Health takes nothing away", arguments: [false, true])
    func restoredOnAnotherPhone(files: Bool) async {
        let server = MealStateServer()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("day-totals-\(UUID().uuidString)")
        var phoneA = MealPhone(server: server, ledger: .onDevice("phone-a", directory: folder))
        await phoneA.reader.addLoose([energy, protein, fat])
        await phoneA.pass()
        #expect(phoneA.states.count == 1)

        phoneA.reader = MealFakeReader()
        phoneA.ledger = files ? .onDevice("phone-b", directory: folder) : .onDevice("phone-b")
        let phoneB = phoneA
        #expect(phoneB.states.isEmpty)
        await phoneB.reader.addLoose([energy])
        await phoneB.pass()
        await phoneB.reader.addLoose([protein])
        await phoneB.pass()
        #expect(server.meal(id) == Self.full)
        #expect(server.received(id).filter { $0.hasSuffix("a state") }.isEmpty, "B names nothing of A's")

        await phoneB.reader.addLoose([fat])
        await phoneB.pass()
        #expect(phoneB.states.count == 1, "whole again, and the state is B's own")
        await phoneB.reader.deleteLoose(fat.id)
        await phoneB.pass()
        #expect(server.meal(id) == ["energy": 400, "protein": 25])
    }

    @Test("two accounts on one phone do not share a state")
    func twoAccounts() async {
        let ledger = DayTotalLedger.onDevice()
        let serverA = MealStateServer()
        let serverB = MealStateServer(account: "account-b")
        _ = await phone(serverB)
        let first = MealPhone(server: serverA, ledger: ledger)
        await first.reader.addLoose([energy, protein, fat])
        await first.pass()
        let second = MealPhone(server: serverB, ledger: ledger, account: "account-b")
        await second.reader.addLoose([energy])
        await second.pass()
        #expect(serverB.received(id).last == "energy replaces null")
        #expect(serverB.meal(id) == Self.full)

        ledger.forget(ownerID: "account-b")
        #expect(first.states.count == 1)
        ledger.forget(ownerID: "account-a")
        #expect(first.states.isEmpty)
    }

    @Test("a server without the key gets no field; once it lists it, the phone says null until it has a state")
    func serverWithoutTheKey() async {
        let server = MealStateServer()
        server.set { $0.knowsReplaces = false }
        let phone = await phone(server)
        await phone.reader.deleteLoose(fat.id)
        await phone.pass()
        #expect(server.received(id) == ["energy+fat+protein replaces absent", "energy+protein replaces absent"])
        #expect(server.meal(id) == ["energy": 400, "protein": 25])
        #expect(phone.ledger.meals(ownerID: "account-a").isEmpty)

        server.set { $0.knowsReplaces = true }
        await phone.reader.addLoose([Fixture.sample(.fiber, 3)])
        await phone.pass()
        #expect(server.received(id).last == "energy+fiber+protein replaces null")
        #expect(phone.states.count == 1)
    }

    @Test("after the update a recent meal goes out once as it is, so that its state is there when it shrinks")
    func updateInPlace() async {
        let server = MealStateServer()
        let phone = await phone(server)
        // 1.8.0 kept the cursor and the index, and no state.
        phone.ledger.forgetAll()
        #expect(await phone.calls() == 1)
        #expect(server.received(id).last == "energy+fat+protein replaces null")
        #expect(await phone.calls() == 0, "once")
        await phone.reader.deleteLoose(fat.id)
        await phone.pass()
        #expect(server.meal(id) == ["energy": 400, "protein": 25])
    }

    @Test("a state is named only with a record of the samples it stands for")
    func stateWithoutRecord() async {
        let server = MealStateServer()
        var phone = await phone(server)
        #expect(phone.states.count == 1)
        phone.defaults = Fixture.defaults()
        LooseMealIndexStore(directory: phone.directory).clear(owner: "account-a")
        await phone.reader.withdraw([.protein])
        await phone.pass()
        #expect(server.received(id).last == "energy+fat replaces null")
        #expect(server.meal(id) == Self.full)
    }

    @Test("a food correlation says null every time and leaves no state")
    func correlation() async {
        let phone = MealPhone(server: MealStateServer())
        let meal = Fixture.correlation([energy, protein])
        await phone.reader.addCorrelation(meal)
        await phone.pass()
        #expect(phone.server.received(meal.id.uuidString) == ["energy+protein replaces null"])
        #expect(phone.ledger.meals(ownerID: "account-a").isEmpty)
    }

    @Test("a data reset forgets the states")
    func dataReset() async {
        let phone = await phone(MealStateServer())
        #expect(phone.states.count == 1)
        HealthDataResetResync.arm(ownerID: "account-a", defaults: phone.defaults)
        await phone.reader.withdraw(Set(NutrientCode.allCases))
        await phone.pass()
        #expect(phone.states.isEmpty)
    }
}

/// What an update and a new phone make the app send by themselves.
@Suite("Meals: an update and a restored backup take nothing away")
struct MealUpdateAndRestoreTests {
    typealias Fixture = NutritionMealSyncTests

    private let energy = Fixture.sample(.energy, 400)
    private let protein = Fixture.sample(.protein, 25)
    private let fat = Fixture.sample(.fat, 12)
    private var id: String {
        LooseMealKey(energy).externalId
    }

    private static let full = ["energy": 400.0, "fat": 12, "protein": 25]

    /// What a build before this one leaves: the cursor and the index, no state.
    private func updated(_ server: MealStateServer) async -> MealPhone {
        let phone = MealPhone(server: server)
        await phone.reader.addLoose([energy, protein, fat])
        await phone.pass()
        phone.ledger.forgetAll()
        return phone
    }

    @Test("a server without the key gets not one call because of the update", arguments: [
        [NutrientCode](), [.protein, .fat]
    ], [true, false])
    func updateOnAnOlderServer(notShown: [NutrientCode], keepsIndex: Bool) async {
        let server = MealStateServer()
        server.set { $0.knowsReplaces = false }
        let phone = await updated(server)
        if !keepsIndex { LooseMealIndexStore(directory: phone.directory).clear(owner: "account-a") }
        await phone.reader.withdraw(Set(notShown))
        #expect(await phone.calls() == 0)
        #expect(await phone.calls() == 0)
        #expect(server.meal(id) == Self.full)
    }

    @Test("with the key a meal the server knows better is refused once, and the update is done with it")
    func updateMeetsAFullerMeal() async {
        let server = MealStateServer()
        let phone = await updated(server)
        let id = id
        server.set { $0.meals[id]?["fiber"] = 3 }
        #expect(await phone.calls() == 1)
        #expect(server.meal(id)?["fiber"] == 3)
        #expect(phone.cursor.resend.isEmpty)
        #expect(await phone.calls() == 0)
    }

    @Test("with the key a meal deleted in HealthLog does not come back through the update")
    func updateMeetsADeletedMeal() async {
        let server = MealStateServer()
        let phone = await updated(server)
        let id = id
        server.set {
            $0.meals[id] = nil
            $0.deletedInHealthLog = [id]
        }
        #expect(await phone.calls() == 1)
        #expect(server.meal(id) == nil)
        #expect(await phone.calls() == 0)
    }

    // MARK: - iPhone B from a backup of iPhone A

    private static let setUp = Fixture.noon.addingTimeInterval(1800)

    /// iPhone B after its first launch: A's settings and index, an Apple Health
    /// of its own.
    private func restored(_ phoneA: MealPhone) -> MealPhone {
        let keychainA = InMemoryKeychain()
        HealthKitAnchorDeviceBinding.reconcile(defaults: phoneA.defaults, keychain: keychainA)
        HealthKitAnchorDeviceBinding.reconcile(defaults: phoneA.defaults, keychain: InMemoryKeychain(), now: Self.setUp)
        var phoneB = phoneA
        phoneB.reader = MealFakeReader()
        phoneB.ledger = .onDevice("phone-b")
        return phoneB
    }

    @Test("a restored iPhone sends its new meals and leaves the older ones whole", arguments: [true, false])
    func restoredPhone(knowsReplaces: Bool) async {
        let server = MealStateServer()
        server.set { $0.knowsReplaces = knowsReplaces }
        let phoneA = MealPhone(server: server)
        let soup = Fixture.correlation([energy, protein])
        await phoneA.reader.addCorrelation(soup)
        await phoneA.reader.addLoose([energy, protein, fat])
        await phoneA.pass()
        let phoneB = restored(phoneA)
        // Sent by A after the backup: B has no record of it.
        let shake = [Fixture.sample(.energy, 90, food: "Shake"), Fixture.sample(.protein, 20, food: "Shake")]
        let shakeID = LooseMealKey(shake[0]).externalId
        await phoneA.reader.addLoose(shake)
        await MealPhone(server: server, reader: phoneA.reader).pass()
        let before = server.state.withLock { $0.meals }

        // B: Apple Health shows a part of everything, and one new meal of each kind.
        await phoneB.reader.addCorrelation(.init(
            id: soup.id, start: soup.start, end: soup.end, foodType: soup.foodType, mealType: nil, members: [energy]
        ))
        await phoneB.reader.addLoose([energy, shake[0]])
        let later = Self.setUp.addingTimeInterval(600)
        let snack = Fixture.sample(.energy, 70, at: later)
        let lunch = Fixture.correlation([Fixture.sample(.energy, 600, at: later)], at: later)
        await phoneB.reader.addLoose([snack])
        await phoneB.reader.addCorrelation(lunch)
        await phoneB.pass()
        #expect(server.meal(LooseMealKey(snack).externalId) == ["energy": 70])
        #expect(server.meal(lunch.id.uuidString) == ["energy": 600])
        for (id, meal) in before {
            #expect(server.meal(id) == meal)
        }

        // The server learns the rule: now B reads everything, still harmless.
        server.set { $0.knowsReplaces = true }
        await phoneB.pass()
        #expect(phoneB.cursor.restoredAt == nil)
        for (id, meal) in before {
            #expect(server.meal(id) == meal)
        }
        #expect(server.received(shakeID).last == "energy replaces null")
        // Apple Health is full, and B may lower what it knows whole.
        await phoneB.reader.addLoose([protein, fat])
        await phoneB.pass()
        await phoneB.reader.deleteLoose(fat.id)
        await phoneB.pass()
        #expect(server.meal(id) == ["energy": 400, "protein": 25])
    }

    @Test("an older meal deleted on the restored iPhone goes once the server knows the rule")
    func deletionWaitsForTheKey() async {
        let server = MealStateServer()
        server.set { $0.knowsReplaces = false }
        let phoneA = MealPhone(server: server)
        await phoneA.reader.addLoose([energy, protein])
        await phoneA.pass()
        let phoneB = restored(phoneA)
        await phoneB.reader.addLoose([energy, protein])
        await phoneB.reader.deleteLoose(energy.id)
        await phoneB.pass()
        await phoneB.reader.deleteLoose(protein.id)
        await phoneB.pass()
        #expect(server.meal(id) == ["energy": 400, "protein": 25])
        #expect(phoneB.cursor.resend == [id])
        server.set { $0.knowsReplaces = true }
        await phoneB.pass()
        #expect(server.meal(id) == nil)
        #expect(phoneB.cursor.resend.isEmpty)
    }

    @Test("what a restored iPhone owes from the backup waits as well on an older server")
    func owedFromTheBackup() async {
        let server = MealStateServer()
        server.set { $0.knowsReplaces = false }
        let phoneA = MealPhone(server: server)
        let soup = Fixture.correlation([energy, protein])
        await phoneA.reader.addCorrelation(soup)
        await phoneA.pass()
        var cursor = phoneA.cursor
        cursor.resend = [soup.id.uuidString]
        NutritionMealCursorStore(defaults: phoneA.defaults).save(cursor, owner: "account-a")
        let phoneB = restored(phoneA)
        await phoneB.reader.addCorrelation(.init(
            id: soup.id, start: soup.start, end: soup.end, foodType: soup.foodType, mealType: nil, members: [energy]
        ))
        await phoneB.pass()
        #expect(server.meal(soup.id.uuidString) == ["energy": 400, "protein": 25])
        #expect(phoneB.cursor.resend == [soup.id.uuidString])
    }
}
