import Foundation

// **A record set aside, and what was written on it.**
//
// A create whose first send may have landed is set aside once the server no
// longer knows its key, and goes out only when the person says so. What was
// written on the record meanwhile shares its fate. Without that the change went
// to an id no server knows, was refused, and was gone: "send again" then brought
// back the value the person had corrected, or the entry they had deleted.
//
// Rows of 1.7.3 meet three more gaps here:
//
// * a correction refused with a 404, because it was sent past its waiting
//   create, comes back in line as soon as that create waits again;
// * a metric defined offline carried no id of its own, so its values found
//   nobody to wait for. When one such metric and one such id are left, they
//   belong together. Otherwise the values are refused and reported, never
//   guessed onto a metric;
// * two entries for one instant (the form had reported an error although the
//   first was queued): the later one goes first, see ``latestFirstPerInstant()``.

extension OutboxReplayService {
    /// The queue in the order and shape this pass works through it.
    func rowsForPass(now: Date) async -> [OutboxQueue.Operation] {
        let rows = await outbox.snapshot
        let user = currentUserProvider()
        let mine = rows.filter { $0.belongs(to: user) }
        guard mine.contains(where: \.touchesPhoneRecord) else { return rows }
        let setAside = await outbox.deadLetteredOperations.filter { $0.belongs(to: user) }
        if let match = Self.unstampedMetric(live: mine, setAside: setAside),
           await (try? outbox.stampEntity(match.entity, onto: match.create)) == true
        {
            return await rowsForPass(now: now)
        }
        var changed = false
        for (create, note) in Self.unconfirmedCreates(setAside) {
            for op in mine where op.depends(on: create) {
                await retainAsDeadLetter(op, reason: .responseUnreadable, lastError: note, now: now)
                changed = true
            }
        }
        let waiting = mine.compactMap(\.ownProvisionalID)
        for op in setAside where waiting.contains(where: op.depends(on:)) {
            changed = await (try? outbox.resubmitDeadLetter(id: op.id)) == true || changed
        }
        return await (changed ? outbox.snapshot : rows).latestFirstPerInstant()
    }

    /// The phone's ids of the creates set aside unconfirmed, with their note.
    private static func unconfirmedCreates(_ setAside: [OutboxQueue.Operation]) -> [String: String] {
        var notes: [String: String] = [:]
        for op in setAside where unconfirmedSince(op.lastError) != nil {
            if let id = op.ownProvisionalID { notes[id] = op.lastError }
        }
        return notes
    }

    /// The one metric without an id of its own and the one id its values name,
    /// or `nil` when there is nothing to match or more than one way to do it.
    static func unstampedMetric(
        live: [OutboxQueue.Operation],
        setAside: [OutboxQueue.Operation]
    ) -> (create: UUID, entity: String)? {
        let rows = live + setAside
        let unstamped = rows.filter { $0.kind == .createCustomMetric && $0.clientEntityId == nil }
        guard unstamped.count == 1, let create = unstamped.first else { return nil }
        let owned = Set(rows.compactMap(\.ownProvisionalID))
        // Named before the metric existed: another one's.
        let older = Set(rows.filter { $0.createdAt < create.createdAt }.compactMap(\.namedMetricID))
        let candidates = Set(rows.compactMap(\.namedMetricID)).subtracting(owned).subtracting(older)
        guard candidates.count == 1, let entity = candidates.first else { return nil }
        return (create.id, entity)
    }
}

extension OutboxQueue {
    /// Gives a create queued without one the id its record stands under on this
    /// phone. `false` when the row is gone or has one.
    func stampEntity(_ entity: String, onto id: UUID) async throws -> Bool {
        try await mutateStore(named: "outbox.stampEntity") { try await $0.stampEntity(entity, onto: id) }
    }
}

extension OutboxQueue.Operation {
    /// Whether this row has to do with a record only this phone knows.
    var touchesPhoneRecord: Bool {
        if let clientEntityId, OutboxQueue.isProvisionalEntityID(clientEntityId) { return true }
        return payload.range(of: Data("\"optimistic-".utf8)) != nil || payload.range(of: Data("\"local-".utf8)) != nil
    }

    /// The phone's id of the custom metric this row changes or adds a value to.
    var namedMetricID: String? {
        struct Named: Decodable {
            let id: String?
            let metricID: String?
        }
        switch kind {
        case .updateCustomMetric, .deleteCustomMetric, .createCustomMetricEntry, .updateCustomMetricEntry, .deleteCustomMetricEntry:
            let named = try? JSONDecoder().decode(Named.self, from: payload)
            return (named?.metricID ?? named?.id).flatMap { OutboxQueue.isProvisionalEntityID($0) ? $0 : nil }
        default:
            return nil
        }
    }

    /// The instant the server knows a reading or a mood by. It takes one entry
    /// per instant and refuses the next (`409 …duplicate_timestamp`).
    var instantKey: String? {
        let decoder = JSONDecoder.hlDefault
        switch kind {
        case .createMeasurement:
            return (try? decoder.decode(Measurement.self, from: payload)).map {
                "reading:\(ownerUserID ?? "")|\($0.kind.rawValue)|\($0.source.rawValue)|\($0.recordedAt.timeIntervalSince1970)"
            }
        case .logMood:
            return (try? decoder.decode(MoodEntry.self, from: payload)).map {
                "mood:\(ownerUserID ?? "")|\($0.moodLoggedAt.timeIntervalSince1970)"
            }
        default:
            return nil
        }
    }
}

extension [OutboxQueue.Operation] {
    /// Of several entries for one instant the server keeps the one it gets
    /// first, so the one made last goes ahead. The others keep their rows: they
    /// follow, are refused, and are reported instead of vanishing.
    func latestFirstPerInstant() -> Self {
        var slots: [String: [Int]] = [:]
        for index in indices {
            if let key = self[index].instantKey { slots[key, default: []].append(index) }
        }
        var ordered = self
        for places in slots.values where places.count > 1 {
            for (place, source) in zip(places, places.reversed()) {
                ordered[place] = self[source]
            }
        }
        return ordered
    }
}
