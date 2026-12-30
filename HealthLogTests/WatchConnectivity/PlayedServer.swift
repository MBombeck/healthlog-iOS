import Foundation
@testable import HealthLog
import Synchronization

/// The server of these tests: today's list and the intake writes, each after
/// a delay of its own. A write changes the list, as on the server.
final class PlayedServer: APIClientProtocol, @unchecked Sendable {
    struct Write: Equatable {
        let path: String
        let status: String
    }

    private struct State {
        var today: [MedicationIntake] = []
        var writes: [Write] = []
        var todayDelay: Duration = .milliseconds(5)
        var todayReads = 0
        var writeDelay: Duration = .milliseconds(5)
        var isOffline = false
        var refusesWrites = false
        var refusesReads = false
        var keepsTakes = false
        var deletes: [String] = []
        var history: [(slot: Date, state: String)]?
        /// The `takenAt` each slot was last written with.
        var settledAt: [Date: Date] = [:]
        /// The version the rows of the intake list carry.
        var version = 3
        var movesEditsTo: Date?
        var namesSlots = false
        var listsMedications = false
    }

    private let state = Mutex(State())

    var today: [MedicationIntake] {
        get { state.withLock(\.today) }
        set { state.withLock { $0.today = newValue } }
    }

    var writes: [Write] {
        state.withLock(\.writes)
    }

    var todayDelay: Duration {
        get { state.withLock(\.todayDelay) }
        set { state.withLock { $0.todayDelay = newValue } }
    }

    /// How often today's list was asked for.
    var todayReads: Int {
        state.withLock(\.todayReads)
    }

    var writeDelay: Duration {
        get { state.withLock(\.writeDelay) }
        set { state.withLock { $0.writeDelay = newValue } }
    }

    var isOffline: Bool {
        get { state.withLock(\.isOffline) }
        set { state.withLock { $0.isOffline = newValue } }
    }

    /// What `dose-history` and `resolved-slots` say; `nil` answers nothing.
    var history: [(slot: Date, state: String)]? {
        get { state.withLock(\.history) }
        set { state.withLock { $0.history = newValue } }
    }

    var refusesWrites: Bool {
        get { state.withLock(\.refusesWrites) }
        set { state.withLock { $0.refusesWrites = newValue } }
    }

    /// Every read fails while writes are answered.
    var refusesReads: Bool {
        get { state.withLock(\.refusesReads) }
        set { state.withLock { $0.refusesReads = newValue } }
    }

    /// Since 1.49.0: a skip that names a taken slot is answered
    /// `alreadyTaken` and writes nothing. One that names the row still does,
    /// and so does an edit (`PUT`), whatever slot it carries.
    var keepsTakes: Bool {
        get { state.withLock(\.keepsTakes) }
        set { state.withLock { $0.keepsTakes = newValue } }
    }

    /// An edit that says nothing about the outcome (a corrected time, a
    /// released pin) moves the take there, and its old slot is open again.
    var movesEditsTo: Date? {
        get { state.withLock(\.movesEditsTo) }
        set { state.withLock { $0.movesEditsTo = newValue } }
    }

    /// Since 1.49.0 the single route answers `slotInstant` too.
    var namesSlots: Bool {
        get { state.withLock(\.namesSlots) }
        set { state.withLock { $0.namesSlots = newValue } }
    }

    /// `/api/medications` answers with the one medication; `false` fails.
    var listsMedications: Bool {
        get { state.withLock(\.listsMedications) }
        set { state.withLock { $0.listsMedications = newValue } }
    }

    /// The query of every delete.
    var deletes: [String] {
        state.withLock(\.deletes)
    }

    /// What the server holds for `slot`, whichever read would say it.
    func holds(at slot: Date) -> String? {
        today.first { $0.scheduledAt == slot }?.status.rawValue ?? history?.first { $0.slot == slot }?.state
    }

    /// A take on the web, on Telegram, on another phone.
    func takeElsewhere(_ slot: Date) {
        settle(slot, id: nil, as: .taken)
        state.withLock { $0.version += 1 }
    }

    /// A take the person recorded. One the server recorded on its own does
    /// not stand against a skip (`holds-take.ts`).
    private func holdsTake(at slot: Date) -> Bool {
        holds(at: slot) == "taken" && today.first { $0.scheduledAt == slot }?.takenVia != "AUTO"
    }

    private func settle(_ slot: Date?, id: String?, as status: IntakeStatus, takenAt: Date? = nil) {
        state.withLock { state in
            let written = slot ?? state.today.first { $0.id == id }?.scheduledAt
            if let written { state.settledAt[written] = takenAt ?? .now }
            state.today = state.today.map { row in
                row.id == id || (id == nil && row.scheduledAt == slot)
                    ? WatchWorld.row(row.id, at: row.scheduledAt, status: status) : row
            }
            state.history = state.history?.map { $0.slot == written ? ($0.slot, status.rawValue) : $0 }
        }
    }

    func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
        if isOffline || (refusesReads && request.method == .get) { throw HLError.offline }
        if request.method == .delete {
            state.withLock { $0.deletes.append(request.query.map(\.0).joined(separator: ",")) }
            return try JSONDecoder.hlDefault.decode(T.self, from: Data("{}".utf8))
        }
        if T.self == [MedicationIntake].self {
            // What the list says is settled when the server answers it, the
            // answer is on its way for the rest of the delay.
            let answer = today
            state.withLock { $0.todayReads += 1 }
            try await Task.sleep(for: todayDelay)
            if let value = answer as? T { return value }
        }
        if T.self == [MedicationWireDTO].self, listsMedications {
            return try JSONDecoder.hlDefault.decode(T.self, from: Data(#"[{"id":"m1","name":"Lisinopril","dose":"5 mg"}]"#.utf8))
        }
        if request.path.hasSuffix("/dose-history"), let history {
            try await Task.sleep(for: todayDelay)
            let envelope = historyEnvelope(of: history)
            if let value = envelope as? T { return value }
        }
        if request.method == .get, request.path == "/api/medications/m1/intake" {
            return try JSONDecoder.hlDefault.decode(T.self, from: intakeList())
        }
        if T.self == ResolvedSlotsWindow.self, let history {
            try await Task.sleep(for: todayDelay)
            let slots = history.map { ResolvedSlotsWindow.Slot(slotInstant: $0.slot, state: $0.state) }
            let window = ResolvedSlotsWindow(medications: [.init(medicationId: "m1", slots: slots)])
            if let value = window as? T { return value }
        }
        guard request.method == .post || request.method == .put, request.path.hasPrefix("/api/medications") else {
            throw HLError.offline
        }
        try await Task.sleep(for: writeDelay)
        if refusesWrites { throw HLError.server(status: 422, code: "refused", message: "refused") }
        let answer = try answer(to: Self.fields(of: request.body), at: request.path, isEdit: request.method == .put)
        return try JSONDecoder.hlDefault.decode(T.self, from: answer)
    }

    private func intakeList() -> Data {
        let (rows, version) = state.withLock { ($0.today, $0.version) }
        let events = rows.map { row in
            #"{"id":"\#(row.id)","scheduledFor":"\#(Self.iso(row.scheduledAt))","syncVersion":\#(version),"#
                + (row.takenAt.map { #""takenAt":"\#(Self.iso($0))","# } ?? "")
                + #""skipped":\#(row.status == .skipped)}"#
        }
        return Data(#"{"events":[\#(events.joined(separator: ","))],"meta":{"total":\#(events.count)}}"#.utf8)
    }

    private func answer(to fields: Fields, at path: String, isEdit: Bool) -> Data {
        // An edit names its row; the slot beside it says where the row stands.
        if keepsTakes, !isEdit, fields.status == "skipped", let slot = fields.slot, holdsTake(at: slot) {
            return Self.alreadyTaken(at: slot, bulk: path.hasSuffix("/bulk"))
        }
        state.withLock { $0.writes.append(Write(path: path, status: fields.status)) }
        let status = IntakeStatus(rawValue: fields.status) ?? .pending
        if isEdit, !fields.saysOutcome, let target = movesEditsTo {
            return moveTake(of: path, to: target)
        }
        // An edit names its row in the path; "late" is the one of the history.
        let edited = isEdit ? path.split(separator: "/").last.map(String.init) : nil
        let named = fields.slot ?? (edited == "late" ? history?.first?.slot : nil)
        settle(named, id: fields.id ?? edited, as: status, takenAt: fields.takenAt)
        let id = fields.id ?? edited ?? "written"
        let slot = today.first { $0.id == id }?.scheduledAt ?? named ?? .now
        let json = if path.hasSuffix("/bulk") {
            #"{"processed":1,"inserted":1,"entries":[{"index":0,"status":"inserted","id":"\#(id)","slotInstant":"\#(Self.iso(slot))"}]}"#
        } else {
            #"{"id":"\#(id)","medicationId":"m1","syncVersion":\#(state.withLock(\.version)),"scheduledFor":"\#(Self.iso(slot))""#
                + (status == .taken ? #","takenAt":"\#(Self.iso(.now))""# : "")
                + (status == .snoozed ? #","snoozedUntil":"\#(Self.iso(.now.addingTimeInterval(1800)))""# : "")
                + (namesSlots ? #","slotInstant":"\#(Self.iso(slot))""# : "")
                + #","skipped":\#(status == .skipped)}"#
        }
        return Data(json.utf8)
    }

    private func historyEnvelope(of history: [(slot: Date, state: String)]) -> MedicationDoseHistoryEnvelope {
        let (rows, settledAt) = state.withLock { ($0.today, $0.settledAt) }
        return MedicationDoseHistoryEnvelope(from: .now, to: .now, rows: history.map { entry in
            MedicationDoseHistoryRow(
                kind: "slot", at: entry.slot, timeOfDay: nil, statusRaw: entry.state,
                intake: .init(
                    id: rows.first { $0.scheduledAt == entry.slot }?.id ?? "late", scheduledFor: entry.slot,
                    takenAt: entry.state == "taken" ? settledAt[entry.slot] ?? .now : nil, skipped: entry.state == "skipped"
                ),
                stateRaw: entry.state
            )
        })
    }

    private func moveTake(of path: String, to target: Date) -> Data {
        let row = path.split(separator: "/").last.map(String.init)
        settle(today.first { $0.id == row }?.scheduledAt ?? history?.first?.slot, id: row, as: .pending)
        return Data(#"{"id":"moved","medicationId":"m1","scheduledFor":"\#(Self.iso(target))","takenAt":"\#(Self.iso(target))"}"#.utf8)
    }

    private static func alreadyTaken(at slot: Date, bulk: Bool) -> Data {
        let json = bulk
            ? #"{"entries":[{"index":0,"status":"alreadyTaken","id":"x","takenAt":"\#(iso(.now))","takenVia":"WEB"}]}"#
            : #"{"id":"x","medicationId":"m1","scheduledFor":"\#(iso(slot))","takenAt":"\#(iso(.now))","alreadyTaken":true}"#
        return Data(json.utf8)
    }

    func sendVoid(_: APIRequest<EmptyPayload>) async throws {
        throw HLError.offline
    }

    func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
        throw HLError.offline
    }

    private static func iso(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    private struct Fields {
        var id: String?
        var status: String
        var slot: Date?
        var takenAt: Date?
        var saysOutcome = true
    }

    /// The row, status and slot a write names, on either intake route.
    private static func fields(of body: Data?) throws -> Fields {
        let object = try JSONSerialization.jsonObject(with: body ?? Data()) as? [String: Any] ?? [:]
        if let entry = (object["entries"] as? [[String: Any]])?.first {
            let slot = (entry["scheduledFor"] as? String).flatMap(IntakeAnsweredSlot.parse)
            return Fields(
                status: entry["skipped"] as? Bool == true ? "skipped" : "taken", slot: slot,
                takenAt: (entry["takenAt"] as? String).flatMap(IntakeAnsweredSlot.parse)
            )
        }
        return Fields(
            id: object["intakeId"] as? String,
            status: object["status"] as? String ?? (object["skipped"] as? Bool == true ? "skipped" : "taken"),
            slot: (object["scheduledFor"] as? String).flatMap(IntakeAnsweredSlot.parse),
            takenAt: (object["takenAt"] as? String).flatMap(IntakeAnsweredSlot.parse),
            saysOutcome: object["status"] != nil || object["skipped"] != nil
        )
    }
}
