import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// #291: the review against the server's contract (`confirm`,
/// `facts/{factId}`), through the real client.
@MainActor
@Suite("Document review: confirm", .serialized, .mockURLSession)
struct DocumentFactsReviewStoreTests {
    /// What went to the server, in order.
    private final class Wire: @unchecked Sendable {
        private struct Sent {
            let method: String
            let path: String
            let body: [String: Any]
        }

        private let lock = NSLock()
        private var stored: [Sent] = []

        func note(_ request: URLRequest) {
            let data = request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            lock.withLock { stored.append(Sent(method: request.httpMethod ?? "", path: request.url?.path ?? "", body: body)) }
        }

        func bodies(_ method: String, _ suffix: String) -> [[String: Any]] {
            lock.withLock { stored.filter { $0.method == method && $0.path.hasSuffix(suffix) }.map(\.body) }
        }

        private static func read(_ stream: InputStream) -> Data {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
                data.append(buffer, count: count)
            }
            return data
        }
    }

    private func makeDocuments() -> DocumentsStore {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.17.0",
            buildNumber: "1"
        )
        let keychain = InMemoryKeychain()
        try? keychain.setString("token", forKey: KeychainKey.authToken)
        // No consent for document AI: the review must work without it.
        return DocumentsStore(repository: DocumentsRepository(
            api: APIClient(environment: env, keychain: keychain, sessionConfiguration: .mock())
        ))
    }

    private nonisolated static func fact(
        _ id: String, _ type: String, _ data: String, status: String = "PENDING", needsReview: Bool = false,
        record: String? = nil, markerField: String = ""
    ) -> String {
        let recordType = record.map { "\"\($0)\"" } ?? "null"
        return #"{"id":"\#(id)","factType":"\#(type)","status":"\#(status)","confidence":0.9,"needsReview":\#(needsReview),"#
            + #""data":\#(data),"provenance":{"sourceText":"","anchored":true,"page":null,"confidence":0.9},"#
            + #""committedRecordId":null,"committedRecordType":\#(recordType)\#(markerField)}"#
    }

    private nonisolated static func detail(_ facts: [String]) -> String {
        #"{"data":{"id":"d1","kind":"LAB_RESULT","title":"Labor","filename":"lab.pdf","mimeType":"application/pdf","#
            + #""byteSize":10,"status":"EXTRACTED","providerType":null,"reportDate":"2026-10-21","documentDate":null,"#
            + #""errorReason":null,"factCount":4,"pendingCount":3,"conditionLinks":[],"servingClass":"inline","#
            + #""createdAt":"2026-10-21T09:00:00.000Z","updatedAt":"2026-10-21T09:00:00.000Z","facts":["#
            + facts.joined(separator: ",") + #"]},"error":null}"#
    }

    private nonisolated static let clear = #"{"label":"Hb","value":13.2,"unit":"g/dL"}"#
    private nonisolated static let unsure = #"{"label":"CRP","value":3,"unit":"mg/L"}"#

    private nonisolated static let facts = [
        fact("clear", "OBSERVATION", clear),
        fact("unsure", "OBSERVATION", unsure, needsReview: true),
        fact("drug", "MEDICATION_STATEMENT", #"{"name":"Lisinopril","dose":"5 mg"}"#),
        fact("done", "OBSERVATION", #"{"label":"TSH","value":1,"unit":"mU/L"}"#, status: "APPROVED"),
        fact("future", "PROCEDURE", "{}")
    ]

    /// - Parameters:
    ///   - confirm: the answer to the confirm; `nil` for one that is cut off.
    ///   - later: the facts from the second read on.
    private func review(
        _ wire: Wire,
        confirm: String?,
        editStatus: Int = 200,
        facts: [String] = Self.facts,
        later: [String]? = nil,
        labs: [LabResultDTO] = []
    ) -> DocumentFactsReviewStore {
        MockURLProtocol.install { request in
            wire.note(request)
            let (status, body): (Int, String)
            switch request.httpMethod {
            case "PATCH" where editStatus != 200:
                (status, body) = (editStatus, #"{"data":null,"error":"no"}"#)
            case "PATCH":
                // The server answers with the fact as it now holds it.
                let sent = wire.bodies("PATCH", "").last ?? [:]
                let data = (try? JSONSerialization.data(withJSONObject: sent)).map { String(bytes: $0, encoding: .utf8) ?? "{}" }
                let id = request.url?.lastPathComponent ?? ""
                (status, body) = (200, #"{"data":\#(Self.fact(id, "OBSERVATION", data ?? "{}")),"error":null}"#)
            case "POST":
                // Broken off on the way: an answer nobody can read.
                (status, body) = (200, confirm.map { #"{"data":\#($0),"error":null}"# } ?? #"{"data":{"appr"#)
            default:
                let isFirst = wire.bodies("GET", "").count == 1
                (status, body) = (200, Self.detail(isFirst ? facts : later ?? facts))
            }
            return (
                HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                Data(body.utf8)
            )
        }
        return DocumentFactsReviewStore(
            documentId: "d1",
            documents: makeDocuments(),
            labs: { labs },
            filesUndatedByDocument: true
        )
    }

    private func lab(_ analyte: String, marker: String? = nil, takenAt: String) -> LabResultDTO {
        LabResultDTO(
            id: "l-\(analyte)", biomarkerId: marker, panel: nil, analyte: analyte, value: 13, unit: "g/dL",
            referenceLow: nil, referenceHigh: nil, takenAt: takenAt, source: "MANUAL", hasNote: false,
            rangeStatus: .unknown, createdAt: takenAt, updatedAt: takenAt
        )
    }

    private func decisions(_ wire: Wire) -> [String: String] {
        let sent = wire.bodies("POST", "/confirm").last?["decisions"] as? [[String: Any]] ?? []
        return Dictionary(uniqueKeysWithValues: sent.compactMap { item in
            guard let id = item["factId"] as? String, let action = item["action"] as? String else { return nil }
            return (id, action)
        })
    }

    @Test("The review shows what is still pending and known, and opening it writes nothing")
    func loadsPendingOnly() async {
        let wire = Wire()
        let review = review(wire, confirm: "{}")
        await review.load()
        #expect(review.rows.map(\.id) == ["clear", "unsure", "drug"])
        #expect(wire.bodies("POST", "").isEmpty)
        #expect(wire.bodies("PATCH", "").isEmpty)
        #expect(!review.isDirty)
        #expect(review.canConfirm, "the clear value stands on take over")
    }

    @Test("A confirm carries only what was decided; an open fact stays")
    func openFactsAreNotSent() async {
        let wire = Wire()
        let review = review(
            wire,
            confirm: #"{"approved":[{"factId":"clear","recordType":"labResult","recordId":"l1"}],"#
                + #""rejected":["drug"],"needsReview":[],"failed":[]}"#
        )
        await review.load()
        review.rows[2].decision = .reject
        #expect(await review.confirm())
        #expect(decisions(wire) == ["clear": "approve", "drug": "reject"])
        #expect(wire.bodies("PATCH", "").isEmpty)
        #expect(review.rows.map(\.id) == ["unsure"])
        #expect(review.writtenRecords == ["labResult"])
    }

    @Test("An unsure value is corrected first, then taken over")
    func unsureIsCorrectedFirst() async {
        let wire = Wire()
        let review = review(
            wire,
            confirm: #"{"approved":[{"factId":"unsure","recordType":"labResult","recordId":"l1"}],"#
                + #""rejected":[],"needsReview":[],"failed":[]}"#
        )
        await review.load()
        review.rows[0].decision = .later
        review.rows[1].decision = .approve
        review.rows[1].fields.value = "4"
        #expect(await review.confirm())
        let edit = wire.bodies("PATCH", "/facts/unsure").first
        #expect(edit?["factType"] as? String == "OBSERVATION")
        #expect(edit?["value"] as? Double == 4)
        #expect(decisions(wire) == ["unsure": "approve"])
    }

    @Test("A refused correction holds back its own fact, the others go")
    func refusedCorrection() async {
        let wire = Wire()
        let review = review(
            wire,
            confirm: #"{"approved":[{"factId":"clear","recordType":"labResult","recordId":"l1"}],"#
                + #""rejected":[],"needsReview":[],"failed":[]}"#,
            editStatus: 422
        )
        await review.load()
        review.rows[1].decision = .approve
        #expect(await review.confirm() == false)
        #expect(decisions(wire) == ["clear": "approve"])
        #expect(review.rows.first { $0.id == "unsure" }?.failure == .notSaved)
        #expect(!review.rows.contains { $0.id == "clear" })
    }

    @Test("A value the server could not file stays with its reason")
    func failedStays() async {
        let wire = Wire()
        let review = review(
            wire,
            confirm: #"{"approved":[],"rejected":[],"needsReview":[],"#
                + #""failed":[{"factId":"clear","reason":"observation.unitMismatch"}]}"#
        )
        await review.load()
        #expect(await review.confirm() == false)
        #expect(review.rows.first?.failure == .unitMismatch)
        #expect(review.rows.first?.showsFields == true)
    }

    @Test("Nothing decided, nothing to confirm; an incomplete value cannot go")
    func confirmNeedsADecision() async {
        let wire = Wire()
        let review = review(wire, confirm: "{}")
        await review.load()
        review.rows[0].fields.unit = ""
        #expect(!review.canConfirm)
        review.rows[0].decision = .later
        #expect(!review.canConfirm)
        #expect(await review.confirm() == false)
        #expect(wire.bodies("POST", "/confirm").isEmpty)
    }

    // MARK: - An answer that does not come

    @Test("A confirm that arrived but was not answered is not called unsaved")
    func lostAnswer() async {
        let wire = Wire()
        let review = review(wire, confirm: nil, later: [
            Self.fact("clear", "OBSERVATION", Self.clear, status: "APPROVED", record: "labResult"),
            Self.fact("unsure", "OBSERVATION", Self.unsure, status: "APPROVED", record: "labResult"),
            Self.fact("drug", "MEDICATION_STATEMENT", #"{"name":"Lisinopril"}"#)
        ])
        await review.load()
        review.rows[1].decision = .approve
        #expect(await review.confirm())
        #expect(review.rows.map(\.id) == ["drug"])
        #expect(review.message == nil)
        #expect(review.writtenRecords == ["labResult"], "the lab list has to read itself again")
    }

    @Test("A confirm that did not arrive keeps what was entered")
    func lostRequest() async {
        let wire = Wire()
        let review = review(wire, confirm: nil)
        await review.load()
        review.rows[0].fields.value = "14"
        #expect(await review.confirm() == false)
        #expect(review.message != nil)
        #expect(review.rows.map(\.id) == ["clear", "unsure", "drug"])
        #expect(review.rows[0].fields.value == "14")
        #expect(review.rows[0].decision == .approve)
        #expect(review.rows.allSatisfy { $0.failure == nil }, "the connection failed, not a fact")
    }

    @Test("A correction refused because the fact is decided takes the fact off the list")
    func decidedBefore() async {
        let wire = Wire()
        let review = review(
            wire,
            confirm: #"{"approved":[],"rejected":[],"needsReview":[],"failed":[]}"#,
            editStatus: 409,
            later: [
                Self.fact("clear", "OBSERVATION", Self.clear, status: "APPROVED", record: "labResult"),
                Self.fact("unsure", "OBSERVATION", Self.unsure, status: "APPROVED", record: "labResult")
            ]
        )
        await review.load()
        review.rows[1].decision = .approve
        #expect(await review.confirm())
        #expect(review.rows.isEmpty)
        #expect(review.writtenRecords == ["labResult"])
    }

    @Test("Facts that were read anew meanwhile are not reported as saved")
    func replacedMeanwhile() async {
        let wire = Wire()
        let review = review(wire, confirm: nil, later: [Self.fact("new", "OBSERVATION", Self.clear)])
        await review.load()
        #expect(await review.confirm() == false)
        #expect(review.message != nil)
        #expect(review.rows.map(\.id) == ["new"])
    }

    // MARK: - Kept already

    @Test("A value kept on that day is marked and starts open; another day does not count")
    func keptAlready() async throws {
        let same = review(Wire(), confirm: "{}", labs: [lab("hb", takenAt: "2026-10-21T12:00:00.000Z")])
        await same.load()
        #expect(same.repeatedIDs == ["clear"])
        #expect(same.rows[0].decision == .later)
        #expect(!same.isDirty)
        same.rows[0].fields.day = try #require(DocumentDetailScreen.parseDay("2026-10-22"))
        #expect(same.repeatedIDs.isEmpty, "the mark follows the day")

        let other = review(Wire(), confirm: "{}", labs: [lab("Hb", takenAt: "2026-10-20T12:00:00.000Z")])
        await other.load()
        #expect(other.repeatedIDs.isEmpty)
        #expect(other.rows[0].decision == .approve)
    }

    @Test("The same value twice in one document starts open the second time")
    func twiceInOneDocument() async {
        let review = review(Wire(), confirm: "{}", facts: [
            Self.fact("first", "OBSERVATION", Self.clear), Self.fact("second", "OBSERVATION", Self.clear)
        ])
        await review.load()
        #expect(review.rows.map(\.decision) == [.approve, .later])
        #expect(review.repeatedIDs == ["second"])
        review.rows[0].decision = .reject
        #expect(review.repeatedIDs.isEmpty)
    }

    @Test("Another marker can only be chosen where the server says it takes one")
    func markerNeedsTheServer() async {
        let review = review(Wire(), confirm: "{}", facts: [
            Self.fact("old", "OBSERVATION", Self.clear),
            Self.fact("open", "OBSERVATION", Self.unsure, markerField: #","biomarkerId":null"#)
        ])
        await review.load()
        #expect(review.rows.map(\.fact.takesMarker) == [false, true])
    }
}
