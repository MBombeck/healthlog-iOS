import Foundation

/// The record's own address book (#279): `GET`/`POST /api/practitioners`,
/// `PATCH`/`DELETE /api/practitioners/{id}` and, on server 1.51, what it
/// already holds as suggestions.
///
/// Network-direct, no disk cache and no outbox: the list is read when the
/// address book or a form opens, never at launch.
public actor PractitionersRepository {
    static let path = "/api/practitioners"
    /// The server's largest page.
    static let pageLimit = 200
    /// Far more pages than an address book has; it only ends the reading.
    static let maxPages = 25

    private let api: APIClientProtocol
    private let swr: SWRCoordinator?

    public init(api: APIClientProtocol, swr: SWRCoordinator? = nil) {
        self.api = api
        self.swr = swr
    }

    /// Every entry, by name; page by page while a page comes back full. A
    /// server before 1.43.8 ignores `offset` and sends its first page again,
    /// so a page without a new entry is the end.
    public func list() async throws -> [PractitionerEntry] {
        var entries: [PractitionerEntry] = []
        var known = Set<String>()
        var offset = 0
        for _ in 0 ..< Self.maxPages {
            let page = try await page(offset: offset)
            let new = page.entries.filter { known.insert($0.id).inserted }
            entries += new
            offset += page.rowCount
            if new.isEmpty || page.rowCount < Self.pageLimit { break }
        }
        return entries
    }

    private func page(offset: Int) async throws -> PractitionerEntryPage {
        var query = [("limit", String(Self.pageLimit))]
        if offset > 0 { query.append(("offset", String(offset))) }
        let request: APIRequest<PractitionerEntryPage> = .get(Self.path, query: query)
        return try await api.send(request)
    }

    /// Adds an entry; the key makes a repeated send of the same body land once.
    public func create(_ body: PractitionerWrite, idempotencyKey: IdempotencyKey) async throws -> PractitionerEntry {
        let request: APIRequest<PractitionerEntry> = try .post(Self.path, body: body, idempotencyKey: idempotencyKey)
        return try await api.send(request)
    }

    /// Changes an entry. The records that name it show the new name, so their
    /// lists are read again.
    public func update(id: String, _ body: PractitionerWrite) async throws -> PractitionerEntry {
        let request: APIRequest<PractitionerEntry> = try .patch(Self.path(id), body: body)
        let saved = try await api.send(request)
        await swr?.invalidate([.visits, .vaccinations])
        return saved
    }

    /// Removes an entry; the visits that name it keep its name.
    public func delete(id: String) async throws {
        let request: APIRequest<EmptyPayload> = .delete(Self.path(id))
        try await api.sendVoid(request)
    }

    /// Practices and specialties already in the address book. Asked only of a
    /// server that lists ``ServerFeatureKey/practitionerSuggestions``.
    public func suggestions() async throws -> PractitionerSuggestions {
        let request: APIRequest<PractitionerSuggestions> = .get(Self.path + "/suggestions")
        return try await api.send(request)
    }

    static func path(_ id: String) -> String {
        "\(path)/\(VisitsRepository.escaped(id))"
    }
}
