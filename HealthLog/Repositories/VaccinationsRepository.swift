import Foundation

/// **Vaccinations (HealthLog#2057)** — `GET`/`POST /api/vaccinations`,
/// `GET`/`PATCH`/`DELETE /api/vaccinations/{id}` with its restore and booster,
/// and the record's own vaccines (`/api/vaccinations/custom`).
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
    public func list(forceRevalidate: Bool = false) async throws -> VaccinationList {
        let api = api
        @Sendable func fetch() async throws -> VaccinationList {
            let request: APIRequest<VaccinationList> = .get(Self.path)
            return try await api.send(request)
        }
        guard let swr else { return try await fetch() }
        return try await swr.fetchCachingFirst(
            .vaccinations,
            decoding: VaccinationList.self,
            forceRevalidate: forceRevalidate,
            fetch: fetch
        )
    }

    /// One dose with its documents; the list leaves those out.
    public func detail(id: String) async throws -> VaccinationDetail {
        let request: APIRequest<VaccinationDetail> = .get(Self.path(id))
        return try await api.send(request)
    }

    /// `201`; the key makes a repeated send land once.
    public func create(_ body: VaccinationCreate, idempotencyKey: IdempotencyKey) async throws -> Vaccination {
        let request: APIRequest<Vaccination> = try .post(Self.path, body: body, idempotencyKey: idempotencyKey)
        let created = try await api.send(request)
        await swr?.invalidate(Self.dependentKeys)
        return created
    }

    public func update(id: String, _ patch: VaccinationPatch) async throws -> VaccinationDetail {
        let request: APIRequest<VaccinationDetail> = try .patch(Self.path(id), body: patch)
        let updated = try await api.send(request)
        await swr?.invalidate(Self.dependentKeys)
        return updated
    }

    /// A soft delete on the server; a booster reminder the dose settled stays.
    public func delete(id: String) async throws {
        let request: APIRequest<EmptyPayload> = .delete(Self.path(id))
        try await api.sendVoid(request)
        await swr?.invalidate(Self.dependentKeys)
    }

    /// Brings a deleted dose back with its documents (`POST .../restore`,
    /// MANAGE like the delete). Restoring a live dose changes nothing.
    public func restore(id: String) async throws -> VaccinationDetail {
        let request: APIRequest<VaccinationDetail> = try .post(
            Self.path(id) + "/restore",
            body: EmptyPayload(),
            idempotencyKey: IdempotencyKey()
        )
        let restored = try await api.send(request)
        await swr?.invalidate(Self.dependentKeys)
        return restored
    }

    /// Plans the booster reminder of a dose. The server keeps one reminder
    /// per antigen, so a repeat moves it and never makes a second.
    public func planBooster(id: String, _ plan: VaccinationBoosterPlan) async throws {
        let request: APIRequest<EmptyPayload> = try .post(
            Self.path(id) + "/booster",
            body: plan,
            idempotencyKey: IdempotencyKey()
        )
        try await api.sendVoid(request)
        await swr?.invalidate(Self.dependentKeys)
    }

    /// Every dose write may move a booster reminder on the server.
    private static let dependentKeys: [CacheKey] = [.vaccinations, .measurementReminders]

    /// The record's own vaccines; an older server without them answers none.
    public func customVaccines() async throws -> [Vaccination.CustomVaccineRef] {
        let request: APIRequest<CustomVaccineList> = .get(Self.customPath)
        return try await api.send(request).vaccines
    }

    /// Adds an own vaccine (`id == nil`) or changes one. A change applies to
    /// every dose that names it, so the list is read again afterwards.
    public func saveCustomVaccine(
        id: String?,
        _ body: CustomVaccineWrite,
        idempotencyKey: IdempotencyKey
    ) async throws -> Vaccination.CustomVaccineRef {
        let request: APIRequest<Vaccination.CustomVaccineRef> = if let id {
            try .patch(Self.customPath(id), body: body)
        } else {
            try .post(Self.customPath, body: body, idempotencyKey: idempotencyKey)
        }
        let saved = try await api.send(request)
        await swr?.invalidate([.vaccinations])
        return saved
    }

    /// Removes an own vaccine; the doses that name it keep its name.
    public func deleteCustomVaccine(id: String) async throws {
        let request: APIRequest<EmptyPayload> = .delete(Self.customPath(id))
        try await api.sendVoid(request)
        await swr?.invalidate([.vaccinations])
    }

    static func path(_ id: String) -> String {
        "\(path)/\(escaped(id))"
    }

    static func customPath(_ id: String) -> String {
        "\(customPath)/\(escaped(id))"
    }

    private static func escaped(_ id: String) -> String {
        id.addingPercentEncoding(
            withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        ) ?? id
    }
}
