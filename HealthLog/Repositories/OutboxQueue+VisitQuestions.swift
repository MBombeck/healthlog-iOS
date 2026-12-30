import Foundation

// Questions for a visit in the outbox (#311): one row per edit, sent one
// after another, so nothing another device wrote is overwritten.

public extension OutboxQueue.Payloads {
    /// `addVisitQuestion`: `POST /api/encounters/{visitId}/questions`.
    struct AddVisitQuestion: Codable, Sendable {
        public let visitId: String
        public let text: String
        public let done: Bool?
        public let index: Int?

        public init(visitId: String, text: String, done: Bool? = nil, index: Int? = nil) {
            self.visitId = visitId
            self.text = text
            self.done = done
            self.index = index
        }
    }

    /// `tickVisitQuestion`: `PATCH /api/encounters/{visitId}/questions/{questionId}`.
    struct TickVisitQuestion: Codable, Sendable {
        public let visitId: String
        public let questionId: String
        public let done: Bool

        public init(visitId: String, questionId: String, done: Bool) {
            self.visitId = visitId
            self.questionId = questionId
            self.done = done
        }
    }
}

extension VisitQuestionEdit {
    /// The outbox row of this edit. `nil` for a removal, which is sent at once
    /// or not at all: the question then stays where it is.
    ///
    /// An addition names its visit, so the questions of one visit keep their
    /// order when an earlier one has to wait.
    func operation(visit: String, key: IdempotencyKey) throws -> OutboxQueue.Operation? {
        let encoder = JSONEncoder.hlDefault
        switch self {
        case let .add(text, done, index):
            let payload = OutboxQueue.Payloads.AddVisitQuestion(visitId: visit, text: text, done: done, index: index)
            return try .init(
                kind: .addVisitQuestion, payload: encoder.encode(payload), idempotencyKey: key.raw, clientEntityId: visit
            )
        case let .tick(id, done):
            let payload = OutboxQueue.Payloads.TickVisitQuestion(visitId: visit, questionId: id, done: done)
            return try .init(kind: .tickVisitQuestion, payload: encoder.encode(payload), idempotencyKey: key.raw)
        case .remove:
            return nil
        }
    }

    /// The edit a stored row holds and the visit it belongs to.
    static func stored(_ op: OutboxQueue.Operation) throws -> (visit: String, edit: VisitQuestionEdit)? {
        let decoder = JSONDecoder.hlDefault
        switch op.kind {
        case .addVisitQuestion:
            let row = try decoder.decode(OutboxQueue.Payloads.AddVisitQuestion.self, from: op.payload)
            return (row.visitId, .add(text: row.text, done: row.done, index: row.index))
        case .tickVisitQuestion:
            let row = try decoder.decode(OutboxQueue.Payloads.TickVisitQuestion.self, from: op.payload)
            return (row.visitId, .tick(id: row.questionId, done: row.done))
        default:
            return nil
        }
    }
}

/// An edit of a visit's questions that so far stands on this phone alone.
struct UnsentVisitQuestion: Identifiable, Equatable, Sendable {
    /// The outbox row.
    let id: UUID
    let edit: VisitQuestionEdit
    /// Its answer never came, so the server may hold it already.
    let mayHaveArrived: Bool
    /// The server refused it, or it waited too long: it goes out again only
    /// when the person says so.
    let isSetAside: Bool

    /// Whether `list`, read from the server, already shows this addition.
    func hasArrived(in list: [VisitQuestion]) -> Bool {
        guard mayHaveArrived, case let .add(text, _, _) = edit else { return false }
        return list.contains { $0.text == text }
    }
}

extension OutboxQueue {
    /// What waits or was set aside for the questions of one visit, oldest
    /// first. A row whose first send is running is left out: its caller shows it.
    func unsentQuestions(ofVisit visit: String) async -> [UnsentVisitQuestion] {
        let user = currentOwnerProvider()
        func unsent(_ op: Operation, isSetAside: Bool) -> UnsentVisitQuestion? {
            guard !isSending(op.id), op.belongs(to: user), let stored = try? VisitQuestionEdit.stored(op),
                  stored.visit == visit else { return nil }
            return UnsentVisitQuestion(
                id: op.id,
                edit: stored.edit,
                mayHaveArrived: OutboxReplayService.unconfirmedSince(op.lastError) != nil,
                isSetAside: isSetAside || op.holdReason(maxAttempts: OutboxReplayService.defaultMaxAttempts) != nil
            )
        }
        let waiting = await snapshot
        let setAside = await deadLetteredOperations
        return waiting.compactMap { unsent($0, isSetAside: false) } + setAside.compactMap { unsent($0, isSetAside: true) }
    }
}

extension OutboxQueue.Operation {
    /// The key the server has to list before this row may go out. The person
    /// can change to a server that has not got the feature, or the server can
    /// go back a version, while the row waits.
    var requiredFeature: ServerFeatureKey? {
        switch kind {
        case .addVisitQuestion, .tickVisitQuestion:
            return .encounterQuestions
        case .createMedicationSideEffect:
            let row = try? JSONDecoder.hlDefault.decode(OutboxQueue.Payloads.CreateMedicationSideEffect.self, from: payload)
            return row.flatMap { SideEffectTaxonomy.entriesBeforeTaxonomy.contains($0.body.entry) ? nil : .sideEffectTaxonomy }
        default:
            return nil
        }
    }
}

extension OutboxReplayService {
    /// Sends a kept edit under the key of its first send. The visit's page
    /// reads the list again once the row is gone.
    func dispatchVisitQuestion(_ op: OutboxQueue.Operation) async throws {
        guard let visitsRepo else {
            throw HLError.unknown("Op-Kind \(op.kind.rawValue): visitsRepo unwired")
        }
        guard let stored = try VisitQuestionEdit.stored(op) else { return }
        try await visitsRepo.replayQuestion(stored.edit, visit: stored.visit, idempotencyKey: op.idempotencyKey)
    }
}
