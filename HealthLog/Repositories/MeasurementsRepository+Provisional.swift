import Foundation

// A reading captured offline stands in the list under a `local-…` id until its
// create reaches the server, and no server route knows that id. A delete or an
// edit of such a row therefore acts on the waiting create itself:
//
// * delete: the create is withdrawn, nothing goes out;
// * edit: the create is rewritten with the corrected reading;
// * the create is going out right now (or may already have landed): the delete
//   or edit is queued behind it under the same `clientEntityId`, and the replay
//   retargets it to the server id once the create lands.
//
// The same outbox seam lets the undo of a delete withdraw a delete that has
// not left the device (`withdrawQueuedDelete`).

extension MeasurementsRepository {
    /// Delete of a row whose create has not reached the server.
    func deleteProvisional(_ localID: String) async throws {
        let decoder = JSONDecoder.hlDefault
        let outcome = await outbox.withdrawPending(acceptingMaybeLanded: false) { op in
            Self.isCreate(op, of: localID, decoder: decoder)
        }
        switch outcome {
        case .withdrawn:
            return
        case .goingOut:
            let payload = try encoder.encode(OutboxQueue.Payloads.DeleteMeasurement(id: localID))
            let op = OutboxQueue.Operation(kind: .deleteMeasurement, payload: payload)
            try await outbox.enqueueDependent(op, on: localID)
        case .absent:
            // Landed in this process: delete the server row. Otherwise the
            // create never got anywhere and there is nothing to delete.
            if let serverID = await outbox.landedServerID(forEntity: localID) {
                try await delete(id: serverID)
            }
        }
    }

    /// Edit of a row whose create has not reached the server. Returns the
    /// reading as it now stands.
    func updateProvisional(_ localID: String, patch: MeasurementPatch, kind: MetricKind) async throws -> Measurement {
        let encoder = encoder
        let decoder = JSONDecoder.hlDefault
        let outcome = await outbox.rewritePending(where: { op in
            Self.isCreate(op, of: localID, decoder: decoder)
        }, payload: { op in
            guard let original = try? decoder.decode(Measurement.self, from: op.payload) else { return nil }
            return try? encoder.encode(original.applyingCreatePatch(patch))
        })
        switch outcome {
        case let .rewritten(payload):
            return try decoder.decode(Measurement.self, from: payload)
        case .absent:
            if let landed = await outbox.landedEntity(localID) {
                return try await update(id: landed.id, patch: patch, kind: kind, diastolicId: landed.peerID)
            }
            // Nothing waits and nothing landed here: the edit has nowhere to go.
            throw HLError.server(status: 404, code: "measurement.notFound", message: "Not a stored measurement")
        case .goingOut:
            let payload = try encoder.encode(OutboxQueue.Payloads.UpdateMeasurement(
                id: localID,
                patch: patch,
                kind: kind,
                // Filled in when the create lands (`applyEntityRemap`).
                diastolicId: nil,
                diastolicValue: patch.diastolic,
                glucoseContext: patch.glucoseContext
            ))
            try await outbox.enqueueDependent(OutboxQueue.Operation(kind: .updateMeasurement, payload: payload), on: localID)
            // The create still waits in the queue: the edit stands on it.
            let pending = await outbox.snapshot.first { Self.isCreate($0, of: localID, decoder: decoder) }
            guard let original = pending.flatMap({ try? decoder.decode(Measurement.self, from: $0.payload) }) else {
                throw HLError.offline
            }
            return original.applyingCreatePatch(patch)
        }
    }

    /// The diastolic row of the pair whose systolic row is `id`: the same
    /// instant, the same source. `nil` when the server has none.
    func diastolicRowID(ofPair id: String) async throws -> String? {
        let read: APIRequest<MeasurementWireDTO> = .get("/api/measurements/\(id)")
        let systolic = try await api.send(read)
        let format = ISO8601DateFormatter.fractional
        let list: APIRequest<MeasurementListWireResponse> = .get("/api/measurements", query: [
            ("type", "BLOOD_PRESSURE_DIA"),
            ("from", format.string(from: systolic.measuredAt.addingTimeInterval(-1))),
            ("to", format.string(from: systolic.measuredAt.addingTimeInterval(1)))
        ])
        return try await api.send(list).measurements
            .first { $0.measuredAt == systolic.measuredAt && $0.source == systolic.source }?.id
    }

    /// Takes back a delete that has not left the device. `true` when it is
    /// gone and never reached the server; the caller then only shows the row
    /// again. Matches the single delete and the blood-pressure pair delete.
    func withdrawQueuedDelete(ids: [String]) async -> OutboxQueue.PendingWithdrawal {
        let wanted = Set(ids)
        let decoder = JSONDecoder.hlDefault
        return await outbox.withdrawPending { op in
            switch op.kind {
            case .deleteMeasurement:
                let payload = try? decoder.decode(OutboxQueue.Payloads.DeleteMeasurement.self, from: op.payload)
                return payload.map { [$0.id] == ids } ?? false
            case .bulkDeleteMeasurements:
                let payload = try? decoder.decode(OutboxQueue.Payloads.BulkDeleteMeasurements.self, from: op.payload)
                return payload.map { Set($0.ids) == wanted } ?? false
            default:
                return false
            }
        }
    }

    /// The waiting create of `localID`: stamped with it, or (queued by a build
    /// before the stamp) carrying it as its payload id.
    private static func isCreate(_ op: OutboxQueue.Operation, of localID: String, decoder: JSONDecoder) -> Bool {
        guard op.kind == .createMeasurement else { return false }
        if let entity = op.clientEntityId { return entity == localID }
        return (try? decoder.decode(Measurement.self, from: op.payload))?.id == localID
    }
}

// Every way a write changes a reading. Each one is a changed copy.

extension Measurement {
    /// The reading a create sent, under the id the server gave it.
    func refreshed(idFromServer: String, diastolicIdFromServer: String? = nil) -> Measurement {
        var saved = self
        saved.id = idFromServer
        saved.bloodPressureDiastolicId = diastolicIdFromServer ?? bloodPressureDiastolicId
        return saved
    }

    /// The reading after an edit: the patch's fields where it has them, the
    /// reading's own elsewhere. What a waiting create then carries, and what the
    /// list shows of an edit that still waits.
    func applyingCreatePatch(_ patch: MeasurementPatch) -> Measurement {
        var next = self
        next.value = switch value {
        case let .bloodPressure(systolic, diastolic):
            .bloodPressure(systolic: patch.value ?? systolic, diastolic: patch.diastolic ?? diastolic)
        case let .scalar(current):
            .scalar(patch.value ?? current)
        }
        next.recordedAt = patch.measuredAt ?? recordedAt
        next.note = patch.clearsNotes ? nil : (patch.notes ?? note)
        if kind == .glucose { next.glucoseContext = patch.glucoseContext ?? glucoseContext }
        return next
    }

    /// The server's answer to an edit, completed with what an answer may leave
    /// out: the id of the diastolic half, without which the next edit would
    /// change the systolic row alone, and on a server before 1.48.0 the glucose
    /// context the person just chose.
    func completed(after edited: Measurement, glucoseContext: GlucoseContext?) -> Measurement {
        var next = self
        next.bloodPressureDiastolicId = bloodPressureDiastolicId ?? edited.bloodPressureDiastolicId
        if edited.kind == .glucose { next.glucoseContext = glucoseContext }
        return next
    }
}
