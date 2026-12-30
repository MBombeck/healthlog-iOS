import Foundation
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif
import Synchronization

/// The intake routes as the server behaves: the route by row keeps no key,
/// the one by slot does, a deleted row is gone for good.
final class IntakeServer: APIClientProtocol, Sendable {
    struct Row: Sendable {
        let id: String
        let slot: Date
        var takenAt: Date?
        var skipped = false
        var key: String?
        var version = 1
        var isDeleted = false
        var amount: String?
        var site: String?
        var via: String?
        var updatedAt = Date.now
    }

    struct State {
        var rows: [Row] = []
        var posts = 0
        var requests: [String] = []
        /// Kept on the medication, like the server does.
        var snoozedUntil: Date?
        var lastEdit: [String: String] = [:]
        /// 1.51: the route by row keeps the key and never writes over a take,
        /// and the edit checks `expectedSyncVersion`.
        var is151 = false
        /// Answers the reads beside today's list, so a store can load.
        var answersEveryRead = false
        /// The first answer to each key, kept for 24 hours since 1.51. A
        /// DELETE is told apart by its path alone, not by its conditions.
        var firstAnswers: [String: Result<Data, HLError>] = [:]
        /// The keys name a dose of another medication.
        var knowsKeysElsewhere = false
        /// Moves the row's version on, once, right after the list was read.
        var changesAfterNextList = false
        /// The bodies of the writes, in order.
        var bodies: [Data] = []
        /// Every write is refused for good.
        var refusesWrites = false
        /// Deletes that named neither a version nor a key.
        var blindDeletes = 0
        /// The slot the single route puts a take on that names none, as its
        /// answer says it (1.49.0).
        var freeSlot: IntakeAnsweredSlot = .unstated
        /// How many rows one page of the list holds.
        var pageSize = Int.max
        /// The doses a pin may name; `nil` takes any.
        var plan: [Date]?
        /// Every POST after a DELETE finds no server, this many times.
        var postsLostAfterDelete = 0
        /// The bulk answers by header, kept for a day like the real ones.
        var bulkAnswers: [String: Data] = [:]
        /// Thrown before the request is worked on.
        var down: HLError?
        /// Thrown after the server has written.
        var answerLost: HLError?
    }

    let state = Mutex(State())

    func set(down: HLError? = nil, answerLost: HLError? = nil) {
        state.withLock { $0.down = down
            $0.answerLost = answerLost
        }
    }

    /// The instants of the doses that stand as taken.
    var taken: [Date] {
        state.withLock { $0.rows.filter { !$0.isDeleted && !$0.skipped }.compactMap(\.takenAt) }
    }

    var skipped: Int {
        state.withLock { $0.rows.count { !$0.isDeleted && $0.skipped } }
    }

    var row: Row? {
        state.withLock { $0.rows.last { !$0.isDeleted } }
    }

    var posts: Int {
        state.withLock { $0.posts }
    }

    func change(_ id: String, _ body: (inout Row) -> Void) {
        state.withLock { state in
            guard let index = state.rows.firstIndex(where: { $0.id == id }) else { return }
            body(&state.rows[index])
            state.rows[index].version += 1
            state.rows[index].updatedAt = .now
        }
    }

    func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
        if let error = state.withLock({ $0.down }) { throw error }
        let call = Call(
            method: request.method,
            path: request.path,
            query: request.query,
            body: request.body,
            key: request.idempotencyKey.raw
        )
        let answer = try state.withLock { state in
            if call.method == .post, state.postsLostAfterDelete > 0, state.requests.contains(where: { $0.hasPrefix("DELETE") }) {
                state.postsLostAfterDelete -= 1
                throw HLError.offline
            }
            return try Self.firstAnswer(&state, to: call)
        }
        if request.method != .get, let lost = state.withLock({ $0.answerLost }) { throw lost }
        return try JSONDecoder.hlDefault.decode(T.self, from: answer)
    }

    private struct Call {
        let method: HTTPMethod
        let path: String
        let query: [(String, String)]
        let body: Data?
        let key: String?
    }

    private static func firstAnswer(_ state: inout State, to call: Call) throws -> Data {
        if call.path.hasSuffix("/bulk"), let key = call.key {
            if let kept = state.bulkAnswers[key] { return kept }
            let first = try answer(&state, to: call)
            state.bulkAnswers[key] = first
            return first
        }
        guard state.is151, call.method == .put || call.method == .delete, let key = call.key else {
            return try answer(&state, to: call)
        }
        let request = "\(key) \(call.method.rawValue) \(call.path) \(call.body.map { String(bytes: $0, encoding: .utf8) ?? "" } ?? "")"
        if let first = state.firstAnswers[request] { return try first.get() }
        let result: Result<Data, HLError>
        do {
            result = try .success(answer(&state, to: call))
        } catch let error as HLError {
            result = .failure(error)
        }
        state.firstAnswers[request] = result
        return try result.get()
    }

    private static func answer(_ state: inout State, to call: Call) throws -> Data {
        state.requests.append("\(call.method.rawValue) \(call.path)")
        let parts = call.path.split(separator: "/").map(String.init)
        let body = call.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        if call.method == .post { state.posts += 1 }
        if call.method != .get, let sent = call.body { state.bodies.append(sent) }
        defer {
            if state.changesAfterNextList, call.method == .get, parts.count == 4 {
                state.changesAfterNextList = false
                state.rows[0].version += 1
            }
        }
        if state.refusesWrites, call.method != .get { throw HLError.server(status: 422, code: "refused", message: "") }
        let answer = try json(&state, to: call, parts: parts, body: body)
        return try JSONSerialization.data(withJSONObject: answer)
    }

    private static func json(_ state: inout State, to call: Call, parts: [String], body: [String: Any]) throws -> Any {
        switch call.method {
        case .get where state.answersEveryRead && parts.last != "intake": [Any]()
        case .get where parts.last != "intake": throw HLError.server(status: 404, code: nil, message: "")
        case .get where parts.count == 3: today(state)
        case .get: list(
                state,
                status: call.query.first { $0.0 == "status" }?.1,
                offset: Int(call.query.first { $0.0 == "offset" }?.1 ?? "") ?? 0
            )
        case .put: try edit(&state, id: parts.last ?? "", body: body)
        case .delete: try delete(&state, id: parts.last ?? "", query: call.query)
        default:
            if parts.last == "bulk" {
                bySlot(&state, entry: (body["entries"] as? [[String: Any]])?.first ?? [:])
            } else if parts.count == 3 {
                try byRow(&state, body: body, key: call.key)
            } else {
                try free(&state, body: body)
            }
        }
    }

    private static func byRow(_ state: inout State, body: [String: Any], key: String?) throws -> Any {
        guard let index = state.rows.firstIndex(where: { $0.id == body["intakeId"] as? String && !$0.isDeleted }) else {
            throw HLError.server(status: 404, code: "medications.notFound", message: "")
        }
        if body["status"] as? String == "snoozed" {
            state.snoozedUntil = instant(body["snoozedUntil"])
            return wire(state.rows[index])
        }
        let isTaken = body["status"] as? String == "taken"
        if state.knowsKeysElsewhere { throw HLError.server(status: 422, code: "medications.intake.idempotencyKey.reused", message: "") }
        if state.is151 {
            if let same = state.rows.first(where: { $0.key == key && key != nil }) { return wire(same) }
            if isTaken, state.rows[index].takenAt != nil {
                var already = wire(state.rows[index])
                already["alreadyTaken"] = true
                return already
            }
            if !isTaken, state.rows[index].takenAt != nil, state.rows[index].via != "AUTO" {
                guard let expected = body["expectedSyncVersion"] as? Int else {
                    var already = wire(state.rows[index])
                    already["alreadyTaken"] = true
                    return already
                }
                guard expected == state.rows[index].version else {
                    throw HLError.server(status: 409, code: IntakeUndoPrecondition.changedSinceSeenCode, message: "")
                }
            }
            state.rows[index].key = key
        }
        if isTaken {
            state.snoozedUntil = nil
            state.rows[index].via = "APP"
            if let site = body["injectionSite"] as? String { state.rows[index].site = site }
        }
        state.rows[index].takenAt = isTaken ? instant(body["takenAt"]) : nil
        state.rows[index].skipped = !isTaken
        state.rows[index].version += 1
        return wire(state.rows[index])
    }

    /// `PUT …/intake/{id}`: a time given without its slot is bound by its
    /// window, which for an early take is no slot at all.
    private static func edit(_ state: inout State, id: String, body: [String: Any]) throws -> Any {
        guard let index = state.rows.firstIndex(where: { $0.id == id && !$0.isDeleted }) else {
            throw HLError.server(status: 404, code: "medications.notFound", message: "")
        }
        if state.is151, let expected = body["expectedSyncVersion"] as? Int, expected != state.rows[index].version {
            throw HLError.server(status: 409, code: IntakeUndoPrecondition.changedSinceSeenCode, message: "")
        }
        state.lastEdit = body.compactMapValues { $0 as? String }
        if let takenAt = body["takenAt"] { state.rows[index].takenAt = instant(takenAt) }
        if let skipped = body["skipped"] as? Bool { state.rows[index].skipped = skipped }
        if let site = body["injectionSite"] { state.rows[index].site = site as? String }
        state.rows[index].version += 1
        let slot = instant(body["scheduledFor"]) ?? state.rows[index].takenAt ?? state.rows[index].slot
        guard slot != state.rows[index].slot else { return wire(state.rows[index]) }
        var moved = state.rows[index]
        state.rows[index].isDeleted = true
        moved = Row(
            id: "row-\(state.rows.count + 1)", slot: slot, takenAt: moved.takenAt, skipped: moved.skipped, amount: moved.amount,
            site: moved.site
        )
        state.rows.append(moved)
        return wire(moved)
    }

    private static func today(_ state: State) -> Any {
        state.rows.filter { !$0.isDeleted }.map { row in
            var json = wire(row)
            json["scheduledAt"] = json["scheduledFor"]
            let isOpen = !row.skipped && row.takenAt == nil
            let until = isOpen ? state.snoozedUntil.flatMap { $0 > .now ? $0 : nil } : nil
            json["snoozedUntil"] = until.map(WireDate.exact)
            json["status"] = row.skipped ? "skipped" : row.takenAt != nil ? "taken" : until != nil ? "snoozed" : "pending"
            json["takenVia"] = row.via
            return json
        }
    }

    /// Who holds the pinned dose: a row with any answer but this very take.
    private static func holder(_ state: State, of pin: Date, takenAt: Date?) -> Row? {
        state.rows.first {
            !$0.isDeleted && $0.slot == pin && ($0.skipped || $0.takenAt != nil) && ($0.skipped || $0.takenAt != takenAt)
        }
    }

    private static func bySlot(_ state: inout State, entry: [String: Any]) -> Any {
        if let pin = instant(entry["forceSlotInstant"]) {
            if let plan = state.plan, !plan.contains(pin) {
                return ["entries": [["index": 0, "status": "skipped", "reason": "force_slot_invalid"]]]
            }
            if let held = holder(state, of: pin, takenAt: instant(entry["takenAt"])) {
                var refusal: [String: Any] = ["index": 0, "status": "skipped", "reason": "force_slot_occupied"]
                if !held.skipped {
                    refusal["takenAt"] = held.takenAt.map(WireDate.exact)
                    refusal["takenVia"] = held.via
                }
                return ["entries": [refusal]]
            }
        }
        let key = entry["idempotencyKey"] as? String
        if state.knowsKeysElsewhere { return ["entries": [["index": 0, "status": "skipped", "reason": "idempotency_key_reused"]]] }
        func answer(_ status: String, _ row: Row) -> Any {
            ["entries": [["index": 0, "status": status, "id": row.id, "syncVersion": row.version, "intake": wire(row)]]]
        }
        if let row = state.rows.first(where: { $0.key == key }) { return answer("duplicate", row) }
        let slot = instant(entry["scheduledFor"]) ?? .now
        guard let index = state.rows.firstIndex(where: { !$0.isDeleted && $0.slot == slot }) else {
            state.rows.append(.init(id: "row-\(state.rows.count + 1)", slot: slot))
            return bySlotWrite(&state, at: state.rows.count - 1, entry: entry, key: key, answer: answer)
        }
        if state.rows[index].takenAt != nil { return answer("alreadyTaken", state.rows[index]) }
        return bySlotWrite(&state, at: index, entry: entry, key: key, answer: answer)
    }

    private static func bySlotWrite(
        _ state: inout State, at index: Int, entry: [String: Any], key: String?, answer: (String, Row) -> Any
    ) -> Any {
        state.rows[index].takenAt = instant(entry["takenAt"])
        state.rows[index].skipped = entry["skipped"] as? Bool == true
        state.rows[index].key = key
        state.rows[index].version += 1
        return answer("updated", state.rows[index])
    }

    private static func free(_ state: inout State, body: [String: Any]) throws -> Any {
        let pin = instant(body["forceSlotInstant"])
        if let pin {
            if let plan = state.plan, !plan.contains(pin) {
                throw HLError.server(status: 422, code: IntakeWriteRefusal.forceSlotInvalidCode, message: "")
            }
            if let held = holder(state, of: pin, takenAt: instant(body["takenAt"])) {
                throw IntakePinHeld(takenAt: held.skipped ? nil : held.takenAt, source: held.skipped ? nil : held.via)
            }
        }
        let key = body["idempotencyKey"] as? String
        if let row = state.rows.first(where: { $0.key == key }) { return wire(row) }
        let takenAt = instant(body["takenAt"])
        state.rows.append(.init(
            id: "row-\(state.rows.count + 1)",
            slot: pin ?? instant(body["scheduledFor"]) ?? takenAt ?? .now,
            takenAt: takenAt,
            key: key,
            amount: body["doseTaken"] as? String,
            site: body["injectionSite"] as? String
        ))
        var answer = wire(state.rows[state.rows.count - 1])
        switch state.freeSlot {
        case .unstated: break
        case .noSlot: answer["slotInstant"] = NSNull()
        case let .slot(slot): answer["slotInstant"] = WireDate.exact(slot)
        }
        return answer
    }

    private static func list(_ state: State, status: String?, offset: Int) -> Any {
        let rows = state.rows.filter { !$0.isDeleted && (status == nil || (status == "skipped" ? $0.skipped : $0.takenAt != nil)) }
        return ["events": rows.dropFirst(offset).prefix(state.pageSize).map(wire), "meta": ["total": rows.count]]
    }

    private static func delete(_ state: inout State, id: String, query: [(String, String)]) throws -> Any {
        guard let index = state.rows.firstIndex(where: { $0.id == id }) else {
            throw HLError.server(status: 404, code: nil, message: "")
        }
        let row = state.rows[index]
        if query.isEmpty { state.blindDeletes += 1 }
        for (name, value) in query {
            let matches = name == "expectedSyncVersion" ? value == String(row.version) : value == row.key
            guard matches else {
                throw HLError.server(status: 409, code: IntakeUndoPrecondition.changedSinceSeenCode, message: "")
            }
        }
        state.rows[index].isDeleted = true
        return [String: Any]()
    }

    private static func wire(_ row: Row) -> [String: Any] {
        var json: [String: Any] = [
            "id": row.id, "medicationId": "med-1", "scheduledFor": WireDate.exact(row.slot),
            "skipped": row.skipped, "syncVersion": row.version
        ]
        json["takenAt"] = row.takenAt.map(WireDate.exact)
        json["idempotencyKey"] = row.key
        json["doseTaken"] = row.amount
        json["injectionSite"] = row.site
        json["updatedAt"] = WireDate.exact(row.updatedAt)
        return json
    }

    private static func instant(_ value: Any?) -> Date? {
        (value as? String).flatMap(WireDate.instant)
    }

    func sendVoid(_ request: APIRequest<EmptyPayload>) async throws {
        _ = try await send(request)
    }

    func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
        throw HLError.unknown("unused")
    }
}
