import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// M3 (BUGHUNT-1-SYNC) — one dose outside the server's `takenAt` bounds
/// (more than five years back, more than five minutes ahead) failed the whole
/// bulk call, and every later sweep read and failed the same doses again.
/// Now such a dose never goes out, and a chunk the route refuses whole without
/// a code is halved until the one dose is found.
@Suite("Dose import: one dose does not block the import (M3)", .serialized, .mockURLSession)
struct DoseImportServerBoundsTests {
    /// The bulk route refuses any body carrying one of `refused` (422, no
    /// code), and otherwise inserts every entry.
    static func serve(_ recorder: MedicationRequestRecorder, refusing refused: Set<String>) {
        MockURLProtocol.install { req in
            recorder.record(req)
            let path = req.url?.path ?? ""
            if path == "/api/medications", req.httpMethod == "GET" {
                let rows = recorder.mirrorPostCount == 0
                    ? []
                    : [(id: "srv-concept-A", name: "Med", externalId: Optional("concept-A"))]
                return (MedFixtures.ok(req), Data(MedFixtures.medListEnvelope(rows).utf8))
            }
            if path == "/api/medications" {
                return (MedFixtures.ok(req), Data(MedFixtures.medEnvelope(id: "srv-concept-A", name: "Med").utf8))
            }
            let body = req.httpBody ?? Self.streamBody(req) ?? Data()
            let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            let entries = object?["entries"] as? [[String: Any]] ?? []
            let ids = entries.compactMap { $0["externalId"] as? String }
            if !refused.isDisjoint(with: ids) {
                let json = #"{"data":null,"error":"Validation failed"}"#
                return (MedFixtures.status(422, req), Data(json.utf8))
            }
            let results = ids.indices.map { #"{"index":\#($0),"status":"inserted","id":"intake-\#($0)"}"# }
            let json = """
            {"data":{"processed":\(ids.count),"inserted":\(ids.count),"updated":0,"duplicates":0,\
            "skipped":[],"entries":[\(results.joined(separator: ","))]},"error":null}
            """
            return (MedFixtures.ok(req), Data(json.utf8))
        }
    }

    /// The body of a request whose bytes come as a stream.
    static func streamBody(_ req: URLRequest) -> Data? {
        guard let stream = req.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }

    static func dose(_ id: String, takenAt: Date) -> AppleHealthDoseRecord {
        AppleHealthDoseRecord(
            eventUUID: id,
            conceptIdentifier: "concept-A",
            logStatus: .taken,
            scheduledAt: takenAt,
            takenAt: takenAt
        )
    }

    static func postedIDs(_ recorder: MedicationRequestRecorder) -> [[String]] {
        recorder.bulkBodies.map { body in
            (body["entries"] as? [[String: Any]] ?? []).compactMap { $0["externalId"] as? String }
        }
    }

    @Test("a dose older than five years is not sent; the dose of yesterday lands and nothing stays pending")
    func doseBeyondFiveYearsIsSettledNotSent() async throws {
        let (api, kc) = MedFixtures.makeAPI()
        let recorder = MedicationRequestRecorder()
        Self.serve(recorder, refusing: ["OLD-DOSE"])
        let now = Date()
        let reader = FakeMedicationReader(
            medications: [AppleHealthMedicationRecord(conceptIdentifier: "concept-A", name: "Med")],
            doses: [
                Self.dose("OLD-DOSE", takenAt: now.addingTimeInterval(-6 * 365 * 24 * 3600)),
                Self.dose("NEW-DOSE", takenAt: now.addingTimeInterval(-24 * 3600))
            ]
        )
        let fixture = try MedFixtures.makeImporter(api: api, keychain: kc, reader: reader)

        let summary = await fixture.importer.sync()

        #expect(Self.postedIDs(recorder).flatMap(\.self) == ["NEW-DOSE"], "the old dose never goes out")
        #expect(summary.dosesInserted == 1)
        #expect(summary.failedBatches == 0)
        #expect(fixture.ledger.pendingIdentities().isEmpty, "the import moves on")
    }

    @Test("a chunk the route refuses whole is halved: every other dose lands, the refused one is settled")
    func refusedChunkIsBisected() async throws {
        let (api, kc) = MedFixtures.makeAPI()
        let recorder = MedicationRequestRecorder()
        Self.serve(recorder, refusing: ["BAD-DOSE"])
        let now = Date()
        let ids = ["D-1", "D-2", "BAD-DOSE", "D-4"]
        let reader = FakeMedicationReader(
            medications: [AppleHealthMedicationRecord(conceptIdentifier: "concept-A", name: "Med")],
            doses: ids.enumerated().map { Self.dose($1, takenAt: now.addingTimeInterval(-Double(3600 * ($0 + 1)))) }
        )
        let fixture = try MedFixtures.makeImporter(api: api, keychain: kc, reader: reader)

        let summary = await fixture.importer.sync()

        #expect(summary.dosesInserted == 3)
        let landed = Set(Self.postedIDs(recorder).filter { !$0.contains("BAD-DOSE") }.flatMap(\.self))
        #expect(landed == ["D-1", "D-2", "D-4"])
        #expect(fixture.ledger.pendingIdentities().isEmpty)
    }
}

// swiftlint:enable force_unwrapping
