import Foundation

/// **Vaccinations (HealthLog#2057)** — `GET`/`POST /api/vaccinations`,
/// `PATCH`/`DELETE /api/vaccinations/{id}`, and the two lists the sheet
/// offers: the record's own vaccines (`GET /api/vaccinations/custom`) and the
/// address book (`GET /api/practitioners`).
///
/// The list is cache-first through the SWR coordinator (`.vaccinations`,
/// 60 s), so the page paints from disk when it opens offline; every write
/// that lands invalidates it. Nothing reads at launch: the store asks only
/// when the page opens, the sheet only when it opens.
///
/// **Network-direct, no outbox**, like the imaging exams: the store shows a
/// write at once and takes it back when the server refuses it; the sheet
/// keeps its idempotency key until the server answers, so a retry after a
/// lost answer records the dose once.
public actor VaccinationsRepository {
    /// The routes; also in the route matrix inventory.
    static let path = "/api/vaccinations"
    static let customPath = "/api/vaccinations/custom"
    /// The address book page the practice picker reads.
    static let practitionerLimit = 200

    private let api: APIClientProtocol
    private let swr: SWRCoordinator?

    public init(api: APIClientProtocol, swr: SWRCoordinator? = nil) {
        self.api = api
        self.swr = swr
    }

    /// `404` on the list: this server has no vaccination route. `403`: the
    /// shared record's grant does not reach the profile section. Either way
    /// there is nothing to show, and neither is an error to put in front of
    /// the person.
    public nonisolated static func isRouteMissing(_ error: Error) -> Bool {
        if case let HLError.server(status, _, _) = error { return status == 404 || status == 403 }
        if case HLError.moduleDisabled = error { return true }
        return false
    }

    /// `404` without a code of its own: the dose is gone (deleted elsewhere).
    /// A `404` naming the practice, the visit or the own vaccine is a refusal
    /// of the body, not a missing dose.
    public nonisolated static func isDoseNotFound(_ error: Error) -> Bool {
        if case let HLError.server(status, code, _) = error {
            return status == 404 && (code == nil || code == "vaccination.not-found")
        }
        return false
    }

    /// Newest dose first, as the server orders it. `forceRevalidate` is the
    /// pull to refresh: past a fresh cache row, never past the offline fallback.
    public func list(forceRevalidate: Bool = false) async throws -> [Vaccination] {
        let api = api
        @Sendable func fetch() async throws -> VaccinationList {
            let request: APIRequest<VaccinationList> = .get(Self.path)
            return try await api.send(request)
        }
        guard let swr else { return try await fetch().vaccinations }
        return try await swr.fetchCachingFirst(
            .vaccinations,
            decoding: VaccinationList.self,
            forceRevalidate: forceRevalidate,
            fetch: fetch
        ).vaccinations
    }

    /// `201`; the key makes a repeated send land once.
    public func create(_ body: VaccinationCreate, idempotencyKey: IdempotencyKey) async throws -> Vaccination {
        let request: APIRequest<Vaccination> = try .post(Self.path, body: body, idempotencyKey: idempotencyKey)
        let created = try await api.send(request)
        await swr?.invalidate([.vaccinations])
        return created
    }

    public func update(id: String, _ patch: VaccinationPatch) async throws -> Vaccination {
        let request: APIRequest<Vaccination> = try .patch(Self.path(id), body: patch)
        let updated = try await api.send(request)
        await swr?.invalidate([.vaccinations])
        return updated
    }

    /// A soft delete on the server; a booster reminder the dose settled stays.
    public func delete(id: String) async throws {
        let request: APIRequest<EmptyPayload> = .delete(Self.path(id))
        try await api.sendVoid(request)
        await swr?.invalidate([.vaccinations])
    }

    /// The record's own vaccines; an older server without them answers none.
    public func customVaccines() async throws -> [Vaccination.CustomVaccineRef] {
        let request: APIRequest<CustomVaccineList> = .get(Self.customPath)
        return try await api.send(request).vaccines
    }

    /// The address book for the "practice or doctor" picker.
    public func practitioners() async throws -> [SeriesPractitioner] {
        let request: APIRequest<PractitionerPage> = .get(
            "/api/practitioners",
            query: [("limit", String(Self.practitionerLimit))]
        )
        return try await api.send(request).practitioners
    }

    static func path(_ id: String) -> String {
        let escaped = id.addingPercentEncoding(
            withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        ) ?? id
        return "\(path)/\(escaped)"
    }
}
