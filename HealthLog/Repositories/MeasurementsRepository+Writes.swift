// Write paths (create / update / delete / replay) split out of MeasurementsRepository.swift (pure move, W-FILELEN).
import Foundation

public extension MeasurementsRepository {
    /// Optimistic create. BP wird zu zwei Wire-Records aufgeteilt — beide teilen
    /// `externalId` (Domain-Measurement-ID), damit Server sie als Paar erkennen kann.
    func create(_ measurement: Measurement) async throws -> Measurement {
        try await create(measurement, idempotencyKey: IdempotencyKey())
    }

    /// ``create(_:)`` under a key the caller chose, for a write that belongs
    /// to another one: the pulse a Siri blood pressure log carries takes a
    /// key derived from the pressure's (#318), stable across Outbox
    /// replays, so the server never books it twice.
    func create(_ measurement: Measurement, idempotencyKey: IdempotencyKey) async throws -> Measurement {
        let payload = try encoder.encode(measurement)
        // A `local-` row is the key a delete or edit before the sync finds
        // this create by (`+Provisional`).
        let entity = OutboxQueue.isProvisionalEntityID(measurement.id) ? measurement.id : nil
        let op = OutboxQueue.Operation(
            kind: .createMeasurement, payload: payload, idempotencyKey: idempotencyKey.raw, clientEntityId: entity
        )
        let saved = try await outbox.writeAhead(op) { [self] in
            let saved = try await postMeasurement(measurement, idempotencyKey: idempotencyKey)
            await invalidateAfterWrite(kind: measurement.kind)
            return saved
        }
        if let entity {
            // A delete or edit queued while this request was out follows it.
            _ = try? await outbox.applyEntityRemap(from: entity, to: saved.id, peerID: saved.bloodPressureDiastolicId)
        }
        return saved
    }

    func replay(_ measurement: Measurement, idempotencyKey: String) async throws -> Measurement {
        // Outbox-replay flushes a previously offline-created measurement.
        // Same cache-invalidation semantics as `create` — the server now has
        // a record the cached recent/series pages don't reflect.
        let saved = try await postMeasurement(measurement, idempotencyKey: IdempotencyKey(raw: idempotencyKey))
        await invalidateAfterWrite(kind: measurement.kind)
        return saved
    }

    /// Delete a single measurement on the server. Server route:
    /// `DELETE /api/measurements/[id]` returns 204 on success.
    ///
    /// On retriable network failure, enqueues `deleteMeasurement` on the
    /// outbox and re-throws so the calling UI can present an offline-banner.
    /// Replay reuses the same `idempotencyKey` so server-side dedup catches
    /// the inevitable replay-after-original-actually-succeeded race.
    ///
    /// **HK-propagation note (T-0 contract):** the iOS-server side is T-0's
    /// scope only. If the measurement carries an `HKMetadataKeyExternalUUID`,
    /// the calling UI is responsible for the HK-side `delete` *before*
    /// invoking this method (so HK-mirror stays in lockstep with server).
    func delete(id: String) async throws {
        try Self.refuseSyntheticRowID(id)
        if OutboxQueue.isProvisionalEntityID(id) {
            return try await deleteProvisional(id)
        }
        let idempotencyKey = IdempotencyKey()
        let payload = try encoder.encode(OutboxQueue.Payloads.DeleteMeasurement(id: id))
        let op = OutboxQueue.Operation(kind: .deleteMeasurement, payload: payload, idempotencyKey: idempotencyKey.raw)
        try await outbox.writeAhead(op) { [self] in
            try await deleteRequest(id: id, idempotencyKey: idempotencyKey)
            await invalidateAfterWriteAllKinds()
        }
    }

    /// A `day:` / `hour:` / `sleep:` key is a bucket the server
    /// synthesised, not a row (`Measurement+SyntheticRow.swift`): `PUT` and
    /// `DELETE` on it answer 404. The UI already offers no edit for such a row;
    /// this refuses it before the wire (and before the Outbox), so no path can
    /// queue a write that can only ever fail. Answered as the 404 the server
    /// would give, which is non-retriable, so the store rolls its optimistic
    /// change back.
    static func refuseSyntheticRowID(_ id: String) throws {
        guard Measurement.isSyntheticServerRowID(id) else { return }
        throw HLError.server(status: 404, code: "measurement.syntheticId", message: "Not a stored measurement")
    }

    /// Outbox-replay path for `deleteMeasurement`. Same semantics as `delete`
    /// but reuses the persisted idempotency-key.
    func replayDelete(id: String, idempotencyKey: String) async throws {
        try await deleteRequest(id: id, idempotencyKey: IdempotencyKey(raw: idempotencyKey))
        await invalidateAfterWriteAllKinds()
    }

    /// Patch an existing measurement (recordedAt + value + note).
    /// Server route: `PUT /api/measurements/[id]` returns the updated row.
    /// PUT (not PATCH): the item route exports GET/PUT/DELETE only — a PATCH
    /// returns 405 Method Not Allowed and the edit is silently lost. The
    /// server's PUT handler is itself partial (only writes the present
    /// `value`/`measuredAt`/`notes` fields), so the partial `MeasurementPatch`
    /// body is unchanged — only the verb differs. Mirrors `MoodRepository`.
    ///
    /// **BP-pair semantics:** Wenn `kind == .bloodPressure` und der
    /// Patch beide Werte (`value` = systolic, `diastolic` = diastolic) trägt
    /// und der Caller den diastolischen Peer kennt (`diastolicId != nil`),
    /// fanoutet diese Methode in ZWEI PUT-Calls (sys-row + dia-row) mit
    /// derselben `Idempotency-Key`. Server-Idempotency-Cache catched
    /// Retries. Returnt das aggregierte Domain-Measurement mit beiden
    /// Peers gemerged.
    ///
    /// On retriable network failure, enqueues `updateMeasurement` on the
    /// outbox (the payload carries the original `MetricKind` + optional
    /// diastolic-peer-id/value so the replay path can drop the right cache
    /// buckets without re-querying the server) and re-throws.
    func update(
        id: String,
        patch: MeasurementPatch,
        kind: MetricKind,
        diastolicId: String? = nil
    ) async throws -> Measurement {
        try Self.refuseSyntheticRowID(id)
        if OutboxQueue.isProvisionalEntityID(id) {
            return try await updateProvisional(id, patch: patch, kind: kind)
        }
        let idempotencyKey = IdempotencyKey()
        let payload = try encoder.encode(OutboxQueue.Payloads.UpdateMeasurement(
            id: id,
            patch: patch,
            kind: kind,
            diastolicId: diastolicId,
            diastolicValue: patch.diastolic,
            glucoseContext: patch.glucoseContext
        ))
        let op = OutboxQueue.Operation(kind: .updateMeasurement, payload: payload, idempotencyKey: idempotencyKey.raw)
        return try await outbox.writeAhead(op) { [self] in
            try await patchRequest(
                id: id,
                patch: patch,
                kind: kind,
                diastolicId: diastolicId,
                idempotencyKey: idempotencyKey
            )
        }
    }

    /// Outbox-replay path for `updateMeasurement`. Honors the BP-pair
    /// semantics persisted on the payload (sys + dia fanout when both
    /// peer-ids are present) and the glucose-context intent (T-2 — applied
    /// to the optimistic Domain row until SB-25 lands server-side
    /// glucose-context support).
    func replayUpdate(
        id: String,
        patch: MeasurementPatch,
        kind: MetricKind,
        idempotencyKey: String,
        diastolicId: String? = nil,
        diastolicValue: Double? = nil,
        glucoseContext: GlucoseContext? = nil
    ) async throws -> Measurement {
        // Re-hydrate the diastolic + glucose-context intents that were
        // suppressed by the wire-shape encoder. Replay needs them so the
        // returned optimistic Domain row reflects the user's edits.
        let hydratedPatch = MeasurementPatch(
            value: patch.value,
            measuredAt: patch.measuredAt,
            notes: patch.notes,
            clearsNotes: patch.clearsNotes,
            diastolic: diastolicValue,
            glucoseContext: patch.sendsGlucoseContext ? patch.glucoseContext : glucoseContext,
            sendsGlucoseContext: patch.sendsGlucoseContext
        )
        return try await patchRequest(
            id: id,
            patch: hydratedPatch,
            kind: kind,
            diastolicId: diastolicId,
            idempotencyKey: IdempotencyKey(raw: idempotencyKey)
        )
    }

    private func deleteRequest(id: String, idempotencyKey: IdempotencyKey) async throws {
        let req: APIRequest<EmptyResponse> = .delete(
            "/api/measurements/\(id)",
            idempotencyKey: idempotencyKey
        )
        _ = try await api.send(req)
    }

    private func patchRequest(
        id: String,
        patch: MeasurementPatch,
        kind: MetricKind,
        diastolicId: String? = nil,
        idempotencyKey: IdempotencyKey
    ) async throws -> Measurement {
        // T-1 BP-pair fanout: when kind is bloodPressure und der Patch
        // einen `diastolic`-Wert trägt und der diastolische Peer bekannt
        // ist, issue ZWEI sequentielle PUTs. Same Idempotency-Key auf
        // beide Legs — Server-Idempotency-Cache deduped Retries innerhalb
        // des 24h-Windows. Reihenfolge: sys-row zuerst (id), dia-row danach
        // (diastolicId). Würde der zweite Leg fehlschlagen, kommt die Row
        // im retriable-Pfad in den Outbox-Queue zurück — kein partial-state-
        // Risiko aus Sicht des Klienten weil die Replay-Path beide Legs
        // erneut issuet (gleicher IdempotencyKey → server dedupt den
        // bereits-erfolgreichen ersten Leg).
        if kind == .bloodPressure, let dia = patch.diastolic, let diastolicId {
            let sysPatch = MeasurementPatch(
                value: patch.value,
                measuredAt: patch.measuredAt,
                notes: patch.notes,
                clearsNotes: patch.clearsNotes
                // diastolic intentionally dropped — separate leg
            )
            // BP-mirror DTOs only carry the note on systolic. A clear goes to
            // both rows, so a note an older writer left on the diastolic row
            // cannot reappear through the `sys ?? dia` read below.
            let diaPatch = MeasurementPatch(
                value: dia,
                measuredAt: patch.measuredAt,
                notes: nil,
                clearsNotes: patch.clearsNotes
            )
            let sysReq: APIRequest<MeasurementWireDTO> = try .put(
                "/api/measurements/\(id)",
                body: sysPatch,
                idempotencyKey: idempotencyKey
            )
            let sysWire = try await api.send(sysReq)
            let diaReq: APIRequest<MeasurementWireDTO> = try .put(
                "/api/measurements/\(diastolicId)",
                body: diaPatch,
                idempotencyKey: idempotencyKey
            )
            let diaWire = try await api.send(diaReq)
            await invalidateAfterWrite(kind: .bloodPressure)
            return Measurement(
                id: sysWire.id,
                kind: .bloodPressure,
                recordedAt: sysWire.measuredAt,
                value: .bloodPressure(systolic: sysWire.value, diastolic: diaWire.value),
                note: sysWire.notes ?? diaWire.notes,
                source: sysWire.source?.toDomain() ?? .manual,
                externalUUID: sysWire.externalId,
                bloodPressureDiastolicId: diaWire.id
            )
        }
        let req: APIRequest<MeasurementWireDTO> = try .put(
            "/api/measurements/\(id)",
            body: patch,
            idempotencyKey: idempotencyKey
        )
        let wire = try await api.send(req)
        // AUDIO fix — we sent this measurement type ourselves, so the server
        // echoing back a type with no chartable `MetricKind` is a contract break,
        // not a silently-droppable list row. Throw with context rather than
        // returning a fabricated value.
        guard let saved = wire.toDomain() else {
            throw HLError.decoding(
                "Write echo returned an unmappable measurement type \(wire.type.rawValue) with no MetricKind"
            )
        }
        // Replay paths share the same cache-invalidation semantics — both the
        // explicit `kind` from the payload (cheap, no decode of the wire) and
        // the wire's own kind (defensive) get invalidated. For non-BP this is
        // the same key; BP fans out via the all-kinds path because the wire
        // returns the single half (sys/dia) the PUT targeted.
        await invalidateAfterWrite(kind: saved.kind)
        if saved.kind != kind {
            await invalidateAfterWrite(kind: kind)
        }
        return saved
    }

    /// Bulk delete by externalUUID (HK reconciliation path).
    /// Server route: `DELETE /api/measurements/by-external-ids` accepts a
    /// JSON body `{ "externalIds": [...] }`. Idempotent — replays on the
    /// same set are no-ops server-side.
    func deleteByExternalIDs(_ ids: [String]) async throws {
        guard !ids.isEmpty else { return }
        let req: APIRequest<EmptyResponse> = try .delete(
            "/api/measurements/by-external-ids",
            body: ExternalIDBatch(externalIds: ids)
        )
        _ = try await api.send(req)
        await invalidateAfterWriteAllKinds()
    }

    /// Drop cache rows affected by a write of a single known kind. Mirrors
    /// `CacheInvalidator.MutationKind.measurementChange(kind:).affectedKeys`
    /// — kept in-actor so writes don't depend on a separate invalidator
    /// instance. Logout-on-401 already wipes the cache wholesale, so this
    /// path only matters for mid-session writes.
    /// `internal` so the series-window test drives it without a full write.
    internal func invalidateAfterWrite(kind: MetricKind) async {
        guard let swr else { return }
        // Every cached all-kinds page (`MeasurementRecentLimits`).
        var keys: [CacheKey] = MeasurementRecentLimits.recentPageKeys + [
            // The per-kind has-data availability slice (5min
            // TTL) was absent from every invalidation set, so the FIRST-EVER
            // reading of a kind didn't surface its tab-strip pill for up to 5 min
            // — the exact symptom the key was created to fix. Drop it on write.
            .measurementAvailability,
            // v0.14.8 INV-home-compliance-slot — `.dashboardSummary` is
            // profile-tz day-anchored. Anchor on the SERVER-PROFILE
            // day (the same zone `DashboardStore` reads with) so this
            // invalidation hits the exact row the dashboard serves — not the
            // device-tz day, which misses for TZ-mismatched users / near midnight.
            .dashboardSummary(day: MedicationDayKey.string(timeZone: profileTimeZone)),
            .healthScore
        ]
        // The kind-scoped recent page (`.measurementsRecentKind`,
        // 45s TTL) backs each metric's chart-detail drill-down but was never
        // invalidated, so a freshly-logged BP/glucose reading was missing from
        // that page for up to 45 s. Drop the written kind's page(s).
        // Every window the series is cached under, "All" included.
        keys.append(contentsOf: MeasurementSeriesWindows.keys(for: kind))
        keys.append(contentsOf: Self.kindScopedRecentKeys(for: kind))
        await swr.invalidate(keys)
    }

    /// The `.measurementsRecentKind` keys a write of `kind`
    /// must drop: every cached limit in every cache-type shape, the paired
    /// blood-pressure page included (`MeasurementRecentLimits`, bughunt #10).
    /// The management-only `:src:` variants stay TTL-bounded (out of the
    /// chart-detail hot path).
    private static func kindScopedRecentKeys(for kind: MetricKind) -> [CacheKey] {
        MeasurementRecentLimits.kindScopedKeys(for: kind)
    }

    /// Fan-out invalidation for paths that don't carry kind context (the
    /// id-only delete + HK bulk-delete-by-external-id reconciler + the
    /// v0.14.8 W3 multi-select bulk delete in `+BulkDelete.swift`, hence
    /// `internal` not `private`). Drops every measurement-series bucket
    /// across every kind plus the recent page + dashboard summary.
    internal func invalidateAfterWriteAllKinds() async {
        guard let swr else { return }
        var keys: [CacheKey] = MeasurementRecentLimits.recentPageKeys + [
            // Profile-TZ day-anchored (see invalidateAfterWrite).
            .dashboardSummary(day: MedicationDayKey.string(timeZone: profileTimeZone)),
            // Availability slice (see invalidateAfterWrite).
            .measurementAvailability,
            .healthScore
        ]
        for kind in MetricKind.allCases {
            keys.append(contentsOf: MeasurementSeriesWindows.keys(for: kind))
            // Drop every kind's chart-detail page too (an
            // id-only / bulk / HK-reconcile delete carries no kind context).
            keys.append(contentsOf: Self.kindScopedRecentKeys(for: kind))
        }
        await swr.invalidate(keys)
    }

    private func postMeasurement(_ measurement: Measurement, idempotencyKey: IdempotencyKey) async throws -> Measurement {
        let dtos = measurement.toCreateDTOs()
        guard !dtos.isEmpty else {
            // Build 1 / item 1.4a — this text reaches the operator verbatim in the
            // capture sheet's error banner, so it is localized rather than a raw
            // German technical string with a wire enum spliced into it. The
            // reachable causes were removed from `supportedKinds` in the same
            // change; this guard remains as the backstop for a future kind whose
            // picker entry lands before its `toCreateDTOs()` arm does.
            throw HLError.unknown(
                String(
                    format: String(localized: "measurement.error.notSerializable"),
                    measurement.kind.displayName
                )
            )
        }
        // BP is two sequential POSTs to the same path. The
        // server's replay cache is keyed on (user, key, method, path), never on
        // the body, so a key shared by both halves made the diastolic POST
        // replay the systolic response and the diastolic row was never written.
        // Each half gets its own cell: the first keeps the caller's key (an
        // outbox entry queued by an older build still replays its systolic
        // half instead of writing it twice), every further half a key derived
        // from it, stable across retries.
        var wires: [MeasurementWireDTO] = []
        for (index, dto) in dtos.enumerated() {
            let req: APIRequest<MeasurementWireDTO> = try .post(
                "/api/measurements",
                body: dto,
                idempotencyKey: idempotencyKey.part(index)
            )
            let wire = try await api.send(req)
            wires.append(wire)
        }
        // Aggregiere zurück zu Domain — für BP merge sys+dia auf demselben Timestamp.
        //
        // The returned id is the id the LIST will carry for
        // this row, because the create-time Apple-Health write stamps it into
        // `HKMetadataKeyExternalUUID` and the server→Health mirror dedups on it.
        // For BP the list merges the pair under the SYSTOLIC id
        // (`MeasurementAggregator.mergeBloodPressure`); this used to return the
        // id of the last POST (the diastolic row), so the sample never matched
        // its own list row. The diastolic id now rides along as the peer, the
        // same shape a list row has (the paired edit path needs it too).
        if measurement.kind == .bloodPressure, wires.count == 2 {
            return measurement.refreshed(idFromServer: wires[0].id, diastolicIdFromServer: wires[1].id)
        }
        return measurement.refreshed(idFromServer: wires.last?.id ?? measurement.id)
    }
}

private extension Measurement {
    /// Tauscht die client-lokale ID gegen die server-zugewiesene aus, behält sonst alles.
    func refreshed(idFromServer: String, diastolicIdFromServer: String? = nil) -> Measurement {
        Measurement(
            id: idFromServer,
            kind: kind,
            recordedAt: recordedAt,
            value: value,
            note: note,
            source: source,
            externalUUID: externalUUID,
            bloodPressureDiastolicId: diastolicIdFromServer ?? bloodPressureDiastolicId,
            glucoseContext: glucoseContext
        )
    }
}
