import Foundation
@testable import HealthLog
import Testing

/// A form that makes one record: the first answer is lost, the person changes
/// the text and saves again. One record, with the new text.
@Suite("One form, one record")
@MainActor
struct RecordFilingTests {
    private struct Row: Equatable {
        let id: Int
        var text: String
    }

    /// Files by key like the server: the same key and body answer the row again,
    /// a changed body under it is a new row.
    private final class Server {
        var rows: [Row] = []
        var answers: [String: Row] = [:]
        var losesAnswers = 0
        var refuses = false

        func post(_ body: String, _ key: IdempotencyKey) throws -> Row {
            if refuses { throw HLError.server(status: 422, code: nil, message: "no") }
            let known = answers[key.raw + body]
            let row = known ?? Row(id: rows.count + 1, text: body)
            if known == nil {
                rows.append(row)
                answers[key.raw + body] = row
            }
            if losesAnswers > 0 {
                losesAnswers -= 1
                throw HLError.network(.timeout)
            }
            return row
        }

        func patch(_ row: Row, _ text: String) -> Row {
            rows[row.id - 1].text = text
            return rows[row.id - 1]
        }
    }

    private func save(_ text: String, _ filing: RecordFiling<String, Row>, _ server: Server) async -> Row? {
        await filing.save(text) { body, attempt in
            try? await attempt.send(body) { try server.post($0, $1) }
        } amend: {
            server.patch($0, text)
        }
    }

    @Test("answer lost, text changed, saved again: one record with the new text")
    func lostAnswerThenChanged() async {
        let server = Server()
        server.losesAnswers = 1
        let filing = RecordFiling<String, Row>()
        #expect(await save("dose", filing, server) == nil)
        #expect(await save("dose, lot AB12", filing, server)?.text == "dose, lot AB12")
        #expect(server.rows == [Row(id: 1, text: "dose, lot AB12")])
        #expect(await save("dose, lot AB13", filing, server)?.text == "dose, lot AB13")
        #expect(server.rows.count == 1, "from then on every save is an edit")
    }

    @Test("answer lost, saved again unchanged: one record")
    func lostAnswerUnchanged() async {
        let server = Server()
        server.losesAnswers = 1
        let filing = RecordFiling<String, Row>()
        _ = await save("dose", filing, server)
        _ = await save("dose", filing, server)
        #expect(server.rows == [Row(id: 1, text: "dose")])
    }

    @Test("a refused text was never filed: the corrected one is the record")
    func refusedThenCorrected() async {
        let server = Server()
        server.refuses = true
        let filing = RecordFiling<String, Row>()
        #expect(await save("dose", filing, server) == nil)
        server.refuses = false
        #expect(await save("dose, corrected", filing, server)?.text == "dose, corrected")
        #expect(server.rows.count == 1)
    }

    /// Keeps doses like the server: by key and body, a removal by id.
    private final class DoseServer {
        var stored: [SeizureRescueDoseDTO] = []
        var steps: [String] = []
        var losesAnswer = false
        var refusesRemoval = false

        func add(_ body: SeizureRescueDoseCreate, _ key: IdempotencyKey) throws -> SeizureRescueDoseDTO {
            let amount = body.doseAmount ?? 0
            let dose = SeizureRescueDoseDTO(
                id: "\(key.raw)-\(amount)", eventId: "e", medicationName: "C", doseAmount: amount, givenAt: body.givenAt
            )
            if !stored.contains(where: { $0.id == dose.id }) {
                stored.append(dose)
                steps.append("add \(amount)")
            }
            guard !losesAnswer else { throw HLError.network(.timeout) }
            return dose
        }

        func remove(_ dose: SeizureRescueDoseDTO) -> Bool {
            steps.append("remove \(dose.doseAmount ?? 0)")
            guard !refusesRemoval else { return false }
            stored.removeAll { $0.id == dose.id }
            return true
        }
    }

    /// A dose given is replaced, not edited. The outdated one goes only after
    /// its replacement stands.
    @Test("a rescue dose is never gone while its corrected one is not filed")
    func rescueDoseReplaced() async {
        let server = DoseServer()
        let filing = RescueDoseFiling()
        func save(_ amount: Double) async -> Bool {
            let body = SeizureRescueDoseCreate(medicationName: "C", doseAmount: amount, givenAt: "2026-12-24T09:00:00Z")
            return await filing.save(body) { body, attempt in
                try? await attempt.send(body) { try server.add($0, $1) }
            } remove: {
                server.remove($0)
            }
        }
        server.losesAnswer = true
        #expect(await !save(0.125))
        server.losesAnswer = false
        server.refusesRemoval = true
        #expect(await !save(0.25), "the old dose still stands: the form says so")
        #expect(server.stored.map(\.doseAmount) == [0.125, 0.25])
        server.refusesRemoval = false
        #expect(await save(0.25))
        #expect(server.stored.map(\.doseAmount) == [0.25])
        #expect(server.steps == ["add 0.125", "add 0.25", "remove 0.125", "remove 0.125"])
    }

    /// A bare key in a form is the bug: it outlives a changed text. The start
    /// sheet of the blood pressure week has no text and renews its key itself.
    @Test("no form holds a bare idempotency key")
    func noBareKeyInScreens() throws {
        let screens = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "HealthLog/Screens")
        let files = try #require(FileManager.default.enumerator(at: screens, includingPropertiesForKeys: nil))
        var holders: [String] = []
        for case let file as URL in files where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            if source.contains(/@State[^\n]*= IdempotencyKey\(\)/) { holders.append(file.lastPathComponent) }
        }
        #expect(holders == ["BloodPressureWeekStartSheet.swift"])
    }
}
