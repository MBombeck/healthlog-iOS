import Foundation

/// **Server 1.50 B (#195)**: the treatment-series routes and the two
/// visit writes Vorsorge makes for them. A thin `actor` like
/// ``EncountersRepository``: no outbox (a series is written while the person
/// looks at it, and a failed write stays in the open sheet), no disk cache.
///
/// The list read is also the probe of ``TreatmentSeriesCapability``: it
/// remembers whether the route exists before it hands the answer on.
public actor TreatmentSeriesRepository {
    /// Address-book entries read for the two pickers. The server caps a page
    /// at 200; an address book past that is searched on the web.
    public static let practitionerLimit = 200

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

    public func create(_ body: TreatmentSeriesWrite) async throws -> TreatmentSeriesDTO {
        try await api.send(.post("/api/treatment-series", body: body))
    }

    public func update(id: String, _ body: TreatmentSeriesWrite) async throws -> TreatmentSeriesDTO {
        try await api.send(.patch("/api/treatment-series/\(id)", body: body))
    }

    /// Soft delete; the sessions stay the visits they are.
    public func delete(id: String) async throws {
        let _: DeleteRecordResult = try await api.send(.delete("/api/treatment-series/\(id)"))
    }

    /// Files or books a visit, as a session of `seriesId` when one is named.
    public func createVisit(_ body: SeriesVisitCreate, idempotencyKey: IdempotencyKey = IdempotencyKey()) async throws -> EncounterDTO {
        try await api.send(.post("/api/encounters", body: body, idempotencyKey: idempotencyKey))
    }

    /// Edits a visit's time, status or series (`seriesId: null` removes it
    /// from its series).
    public func updateVisit(id: String, _ body: SeriesVisitUpdate) async throws -> EncounterDTO {
        try await api.send(.patch("/api/encounters/\(id)", body: body))
    }

    /// The address book for the "ordered by" and "given by" pickers.
    public func practitioners() async throws -> [SeriesPractitioner] {
        let request: APIRequest<PractitionerPage> = .get(
            "/api/practitioners",
            query: [("limit", String(Self.practitionerLimit))]
        )
        return try await api.send(request).practitioners
    }
}

/// `data` of `GET /api/practitioners`, a bare array; one unreadable entry
/// drops alone.
struct PractitionerPage: Decodable, Sendable {
    let practitioners: [SeriesPractitioner]

    init(from decoder: Decoder) throws {
        let rows = (try? decoder.singleValueContainer().decode([Lenient<SeriesPractitioner>].self)) ?? []
        practitioners = rows.compactMap(\.value)
    }
}
