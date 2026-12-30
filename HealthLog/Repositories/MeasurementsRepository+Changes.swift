import Foundation

/// One page of what happened to readings on the server since a cursor.
struct MeasurementChangePage: Sendable {
    /// Where the next page starts. Opaque: sent back as it came.
    let cursor: String?
    let hasMore: Bool
    /// The cursor is too old, or the account was restored or reset since. What
    /// was deleted in between is not known, so nothing may be concluded from it.
    let cursorExpired: Bool
    let deletedIDs: [String]
    let changed: [Measurement]
}

extension MeasurementsRepository {
    /// The first server that takes `start=now`. An older one ignores it and
    /// starts at the oldest row of the account.
    static let changesFromNowMinimumServerVersion = "1.47.1"

    /// `GET /api/sync/changes`. Without a cursor: a page without rows that
    /// starts now. The feed also carries mood, doses and cycle days; they are
    /// not read here.
    ///
    /// A deletion is a row the server names as deleted. A reading missing from
    /// a list is no deletion: every list is cut somewhere.
    func measurementChanges(after cursor: String?) async throws -> MeasurementChangePage {
        let request: APIRequest<MeasurementChangesWire> = .get(
            "/api/sync/changes",
            query: cursor.map { [("cursor", $0), ("limit", "200")] } ?? [("start", "now")]
        )
        let body = try await api.send(request)
        let rows = body.changes?.measurements
        // A pressure is two rows. A half without its partner on the page is no
        // reading; the measurement list brings the pair.
        let changed = MeasurementAggregator.mergeBloodPressure(rows?.upserts.measurements ?? []).filter {
            $0.kind != .bloodPressure || $0.bloodPressureDiastolicId != nil
        }
        return MeasurementChangePage(
            cursor: body.cursor,
            hasMore: body.hasMore ?? false,
            cursorExpired: body.cursorExpired ?? false,
            deletedIDs: rows?.tombstones.map(\.id) ?? [],
            changed: changed
        )
    }
}

/// The part of the feed read here.
struct MeasurementChangesWire: Decodable, Sendable {
    struct Changes: Decodable, Sendable {
        let measurements: Block?
    }

    struct Block: Decodable, Sendable {
        let upserts: MeasurementListWireResponse
        let tombstones: [Tombstone]

        private enum CodingKeys: String, CodingKey {
            case tombstones
        }

        init(from decoder: Decoder) throws {
            tombstones = try decoder.container(keyedBy: CodingKeys.self).decode([Tombstone].self, forKey: .tombstones)
            upserts = try MeasurementListWireResponse(changedRowsFrom: decoder)
        }
    }

    struct Tombstone: Decodable, Sendable {
        let id: String
    }

    let cursor: String?
    let hasMore: Bool?
    let cursorExpired: Bool?
    let changes: Changes?
}
