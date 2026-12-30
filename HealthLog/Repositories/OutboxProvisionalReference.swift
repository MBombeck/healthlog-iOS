import Foundation

// A record made without a connection stands in the app under an id only this
// phone knows (`optimistic-…`) until its create lands. Everything written on it
// meanwhile names that id: an edit, a delete, a value of a metric defined offline,
// a lab reading of a marker made offline. No server route knows it.
//
// One rule for all of them, instead of one per kind:
//
// * such a write waits behind the create, it is never sent with the id
//   (`OutboxQueue.writeAhead`);
// * the replay holds it while the create waits (`OutboxReplayService.runOnce`);
// * once the create has landed, every waiting row that names the id is
//   rewritten to the server's, wherever in the payload it stands
//   (`OutboxStore.applyEntityRemap`), so a restart in between changes nothing.
//
// * a create that was set aside (`OutboxHoldReason/unconfirmedTooLong`) takes
//   what names it along, and brings it back when the person sends it again
//   (`+SetAside`).
//
// A reading and a mood have a finer way of their own (`+Provisional`): their
// waiting create can be corrected in place.

extension OutboxQueue {
    /// The id of a record the server has not seen yet. The one place that makes
    /// one: the store shows it, and the create carries it as `clientEntityId`.
    nonisolated static func makeProvisionalEntityID() -> String {
        ProvisionalReference.prefix + UUID().uuidString
    }
}

enum ProvisionalReference {
    static let prefix = "optimistic-"

    /// Creates whose payload carries the provisional id as the record's own
    /// (it doubles as `externalId`). It must stay: another body under the same
    /// idempotency key would be a second record.
    private static let ownsPayloadID: Set<OutboxQueue.Operation.Kind> = [.createMeasurement, .logMood]

    /// The record's own id out of such a payload, for a row queued before the
    /// `clientEntityId` stamp.
    fileprivate static func ownID(in payload: Data, kind: OutboxQueue.Operation.Kind) -> String? {
        struct Named: Decodable { let id: String }
        guard ownsPayloadID.contains(kind) else { return nil }
        return (try? JSONDecoder().decode(Named.self, from: payload))?.id
    }

    /// The first `optimistic-…` id a payload names, or `nil`.
    static func first(in payload: Data) -> String? {
        guard let start = payload.range(of: Data("\"\(prefix)".utf8)),
              let end = payload.range(of: Data("\"".utf8), in: start.upperBound ..< payload.endIndex) else { return nil }
        return String(bytes: payload[payload.index(after: start.lowerBound) ..< end.lowerBound], encoding: .utf8)
    }

    /// Whether a payload of this kind depends on `id`.
    static func names(_ id: String, in payload: Data, kind: OutboxQueue.Operation.Kind) -> Bool {
        !ownsPayloadID.contains(kind) && payload.range(of: Data("\"\(id)\"".utf8)) != nil
    }

    /// `payload` with every mention of `id` replaced, or `nil` when it has none.
    static func retargeted(
        _ payload: Data,
        kind: OutboxQueue.Operation.Kind,
        from id: String,
        to serverID: String
    ) -> Data? {
        guard names(id, in: payload, kind: kind) else { return nil }
        let old = Data("\"\(id)\"".utf8)
        let new = Data("\"\(serverID)\"".utf8)
        var result = payload
        var from = result.startIndex
        while let hit = result.range(of: old, in: from ..< result.endIndex) {
            result.replaceSubrange(hit, with: new)
            from = result.index(hit.lowerBound, offsetBy: new.count)
        }
        return result
    }
}

extension OutboxQueue.Operation {
    /// This row with every provisional id that has landed replaced, in the
    /// stamp as in the payload: what `OutboxStore.applyEntityRemap` stores.
    func retargeted(by landed: [String: String]) -> Self {
        var row = self
        for (id, serverID) in landed {
            if row.clientEntityId == id { row.clientEntityId = serverID }
            if let payload = ProvisionalReference.retargeted(row.payload, kind: kind, from: id, to: serverID) {
                row.payload = payload
            }
        }
        return row
    }

    /// Whether this row can only be sent after one of `creates` has landed.
    func waitsBehind(_ creates: Set<String>) -> Bool {
        guard !creates.isEmpty else { return false }
        return creates.contains { ProvisionalReference.names($0, in: payload, kind: kind) }
    }

    /// The provisional id this create will give up for the server's.
    ///
    /// Never one its payload names as another record's: up to 1.7.3 the value of
    /// a metric defined offline was stamped with the metric's id. Taken for its
    /// own, the value would wait for itself, and once sent it would hand its
    /// server id to every other value of the metric.
    var ownProvisionalID: String? {
        guard Self.creatingKinds.contains(kind),
              let id = clientEntityId ?? ProvisionalReference.ownID(in: payload, kind: kind),
              OutboxQueue.isProvisionalEntityID(id),
              !ProvisionalReference.names(id, in: payload, kind: kind) else { return nil }
        return id
    }

    /// Whether this row changes or belongs to the record `id` stands for.
    func depends(on id: String) -> Bool {
        ownProvisionalID != id && (clientEntityId == id || ProvisionalReference.names(id, in: payload, kind: kind))
    }

    private static let creatingKinds: Set<Kind> = [
        .createMeasurement, .logMood, .createLab, .createBiomarker, .createCustomMetric, .createCustomMetricEntry,
        .createAllergy, .createFamilyHistory, .createIllnessEpisode
    ]
}
