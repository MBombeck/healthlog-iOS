import Foundation

/// **Server 1.50 B (#195)**: the treatment-series routes. A thin `actor` like
/// ``EncountersRepository``: no outbox (a series is written while the person
/// looks at it, and a failed write stays in the open sheet), no disk cache.
///
/// The list read is also the probe of ``TreatmentSeriesCapability``: it
/// remembers whether the route exists before it hands the answer on.
public actor TreatmentSeriesRepository {
    private let api: APIClientProtocol
    private let defaults: UserDefaults

    public init(api: APIClientProtocol, defaults: UserDefaults = .standard) {
        self.api = api
        self.defaults = defaults
    }

    /// The live series, open ones first (server order).
    public func list() async throws -> [TreatmentSeriesDTO] {
        let request: APIRequest<TreatmentSeriesList> = .get("/api/treatment-series")
        do {
            let answer = try await api.send(request)
            TreatmentSeriesCapability.record(.available, defaults: defaults)
            return answer.series
        } catch {
            TreatmentSeriesCapability.record(TreatmentSeriesCapability.Probe(error: error), defaults: defaults)
            throw error
        }
    }

    /// One series with its sessions (`visits`, oldest first).
    public func series(id: String) async throws -> TreatmentSeriesDTO {
        try await api.send(.get("/api/treatment-series/\(id)"))
    }

    /// The key belongs to the form (``CreateAttempt``).
    public func create(_ body: TreatmentSeriesWrite, idempotencyKey: IdempotencyKey) async throws -> TreatmentSeriesDTO {
        try await api.send(.post("/api/treatment-series", body: body, idempotencyKey: idempotencyKey))
    }

    public func update(id: String, _ body: TreatmentSeriesWrite) async throws -> TreatmentSeriesDTO {
        try await api.send(.patch("/api/treatment-series/\(id)", body: body))
    }

    /// Soft delete; the sessions stay the visits they are.
    public func delete(id: String) async throws {
        let _: DeleteRecordResult = try await api.send(.delete("/api/treatment-series/\(id)"))
    }
}
