import Foundation

/// The symptom occurrences filed
/// against an illness episode, and the symptoms they name.
///
/// - `GET /api/symptoms/events?episodeId=`: the occurrences linked to one
///   episode, newest first. **Never by time span**: an occurrence belongs to
///   an episode only through its link (server v1.43.4). A page holds at most
///   500; the read pages on with `to` set to the oldest time seen, as the
///   contract says, and drops the one row both pages share.
/// - `GET /api/symptoms/definitions?includeHidden=true`: the labels, hidden
///   ones too, because an occurrence of a hidden symptom stays listed.
/// - `POST`, `PATCH` and `DELETE` on `/api/symptoms/events[/{id}]` and on
///   `/api/symptoms/definitions[/{id}]`.
///
/// **A new occurrence goes through the outbox** (`createSymptomEvent`), as on
/// the web several symptoms that came together are logged in one go, and a
/// flare is often logged with no signal. Stored before it is sent, it goes
/// out again under the same key once the server is reachable. **Edits and
/// deletes have no outbox, on purpose**, like the life-circumstance answers:
/// they are a deliberate act on an open page, and a failure stays visible on
/// that page with its reason. Every write carries an `Idempotency-Key`.
///
/// Symptoms ride the illness module: a refusal is `403 illness.disabled`
/// (``IllnessRepository/isIllnessDisabled(_:)`` reads it).
public actor SymptomEventsRepository {
    private let api: APIClientProtocol
    /// `nil` only where no queue exists (the replay itself, older tests):
    /// a create then goes straight to the wire as before.
    private let outbox: OutboxQueue?
    private let encoder: JSONEncoder

    public init(api: APIClientProtocol, outbox: OutboxQueue? = nil, encoder: JSONEncoder = .hlDefault) {
        self.api = api
        self.outbox = outbox
        self.encoder = encoder
    }

    /// From this server on, `episodeId` filters by the link. An older server
    /// ignores the query and would answer with every occurrence of the record,
    /// so the episode page shows no symptoms there (Regel 10).
    static let minimumServerVersion = "1.43.4"
    static let eventsPath = "/api/symptoms/events"
    static let definitionsPath = "/api/symptoms/definitions"
    static let pageLimit = 500
    /// Ten pages are 5000 occurrences on one episode; the read stops there.
    static let maxPages = 10

    // MARK: - Reads

    public func events(episodeId: String) async throws -> [SymptomEvent] {
        var collected: [SymptomEvent] = []
        var seen = Set<String>()
        var before: String?
        for _ in 0 ..< Self.maxPages {
            var query: [(String, String)] = [("episodeId", episodeId), ("limit", String(Self.pageLimit))]
            if let before { query.append(("to", before)) }
            let request: APIRequest<SymptomEventPage> = .get(Self.eventsPath, query: query)
            let page = try await api.send(request)
            for event in page.events where seen.insert(event.id).inserted {
                collected.append(event)
            }
            guard page.hasMore, let oldest = page.events.last?.occurredAt, oldest != before else { break }
            before = oldest
        }
        // The route already narrows to the link; this keeps a wider answer
        // from ever showing another episode's occurrence here.
        return collected.filter { $0.episodeId == episodeId }
    }

    /// How many of the newest occurrences the last-intensity read takes, as
    /// the web does (`LATEST_EVENTS_LIMIT`).
    static let latestEventsLimit = 200

    /// Each symptom's last intensity, from the newest occurrences of the
    /// whole record: the value a picked symptom starts on.
    public func latestIntensities() async throws -> [String: Int] {
        let request: APIRequest<SymptomEventPage> = .get(
            Self.eventsPath,
            query: [("limit", String(Self.latestEventsLimit))]
        )
        return try await SymptomUsage.latestIntensities(api.send(request).events)
    }

    public func definitions() async throws -> [SymptomDefinition] {
        let request: APIRequest<SymptomDefinitionList> = .get(Self.definitionsPath, query: [("includeHidden", "true")])
        return try await api.send(request).definitions
    }

    // MARK: - Definitions (#285)

    /// `POST /api/symptoms/definitions`. No outbox, like every edit here: the
    /// new symptom is picked right away and needs the server's id.
    public func createDefinition(_ body: SymptomDefinitionCreate) async throws -> SymptomDefinition {
        let request: APIRequest<SymptomDefinition> = try .post(Self.definitionsPath, body: body)
        return try await api.send(request)
    }

    public func updateDefinition(id: String, _ patch: SymptomDefinitionPatch) async throws {
        let request: APIRequest<SymptomDefinition> = try .patch("\(Self.definitionsPath)/\(id)", body: patch)
        _ = try await api.send(request)
    }

    /// Deletes the symptom and every occurrence of it (`purge`); hiding is an
    /// update.
    public func deleteDefinition(id: String) async throws {
        let request = APIRequest<EmptyResponse>(
            method: .delete,
            path: "\(Self.definitionsPath)/\(id)",
            query: [("purge", "true")],
            idempotencyKey: IdempotencyKey()
        )
        _ = try await api.send(request)
    }

    // MARK: - Writes

    /// `POST /api/symptoms/events`, stored in the outbox first when one is
    /// wired (``OutboxQueue/writeAhead(_:now:send:)``). A failure worth a
    /// retry re-throws with the row kept; ``isQueued(_:)`` reads that.
    @discardableResult
    public func create(_ body: SymptomEventCreate) async throws -> SymptomEvent {
        let key = IdempotencyKey()
        let api = api
        let send: @Sendable () async throws -> SymptomEvent = {
            let request: APIRequest<SymptomEvent> = try .post(Self.eventsPath, body: body, idempotencyKey: key)
            return try await api.send(request)
        }
        guard let outbox else { return try await send() }
        let payload = try encoder.encode(OutboxQueue.Payloads.CreateSymptomEvent(body: body))
        let op = OutboxQueue.Operation(kind: .createSymptomEvent, payload: payload, idempotencyKey: key.raw)
        return try await outbox.writeAhead(op, send: send)
    }

    /// Replay drain for `createSymptomEvent`: the same write under the key
    /// the first send carried.
    public func replayCreate(_ body: SymptomEventCreate, idempotencyKey: String) async throws {
        let request: APIRequest<SymptomEvent> = try .post(
            Self.eventsPath, body: body, idempotencyKey: IdempotencyKey(raw: idempotencyKey)
        )
        _ = try await api.send(request)
    }

    /// What logging several symptoms at once came to.
    public struct BatchOutcome: Sendable {
        /// The symptoms written or kept in the outbox, in the order sent.
        public var saved: [String] = []
        /// How many of `saved` wait in the outbox.
        public var queued = 0
        /// The refusal that stopped the run; the symptoms after it were not
        /// sent.
        public var failure: (any Error)?
    }

    /// Several symptoms that came together, one `POST` each, one after the
    /// other, as the web does (`useLogSymptomEvents`). A write the outbox
    /// keeps counts as saved and the run goes on; a refusal stops it, so the
    /// page keeps only what did not land and saving again writes the rest
    /// once.
    public func createAll(_ bodies: [SymptomEventCreate]) async -> BatchOutcome {
        var outcome = BatchOutcome()
        for body in bodies {
            do {
                try await create(body)
            } catch where outbox != nil && Self.isQueued(error) {
                outcome.queued += 1
            } catch {
                outcome.failure = error
                return outcome
            }
            outcome.saved.append(body.definitionId)
        }
        return outcome
    }

    /// The write failed in a way the outbox keeps it for (``OutboxQueue/writeAhead(_:now:send:)``):
    /// a retriable failure, or a send the system cancelled with its row kept.
    /// A failed store throws `notPersisted`, which is not queued.
    public nonisolated static func isQueued(_ error: Error) -> Bool {
        guard let hl = error as? HLError else { return false }
        return hl.shouldPersistToOutbox
    }

    @discardableResult
    public func update(id: String, _ patch: SymptomEventPatch) async throws -> SymptomEvent {
        let request: APIRequest<SymptomEvent> = try .patch("\(Self.eventsPath)/\(id)", body: patch)
        return try await api.send(request)
    }

    public func delete(id: String) async throws {
        let request: APIRequest<EmptyResponse> = .delete("\(Self.eventsPath)/\(id)")
        _ = try await api.send(request)
    }

    // MARK: - Errors

    /// `422 symptoms.episode.notOpen`: the chosen episode did not run at the
    /// occurrence's time (or no longer exists).
    public nonisolated static func isEpisodeNotOpen(_ error: Error) -> Bool {
        if case let HLError.server(status, code, _) = error {
            return status == 422 && code == "symptoms.episode.notOpen"
        }
        return false
    }

    /// `422 symptoms.definition.limitReached`: no further own symptom can be
    /// shown.
    public nonisolated static func isDefinitionLimit(_ error: Error) -> Bool {
        if case let HLError.server(_, code, _) = error {
            return code == "symptoms.definition.limitReached"
        }
        return false
    }

    /// `404`: the occurrence (or the symptom it names) is gone.
    public nonisolated static func isGone(_ error: Error) -> Bool {
        if case let HLError.server(status, _, _) = error {
            return status == 404
        }
        return false
    }
}
