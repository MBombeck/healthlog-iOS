import Foundation
@testable import HealthLog
import Synchronization
import Testing

/// Opening a medication's page reads what the page shows. Three tablets a day
/// for a year are 38 pages of intakes; with the server's ledger one is enough.
@MainActor
@Suite("Medication page: the history is read as far as it is needed")
struct MedicationDetailHistoryLoadTests {
    private final class PagedAPI: APIClientProtocol, @unchecked Sendable {
        private let pages = Mutex(0)
        let hasLedger: Bool

        init(hasLedger: Bool) {
            self.hasLedger = hasLedger
        }

        var pagesRead: Int {
            pages.withLock { $0 }
        }

        func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
            let json: String
            if request.path.hasSuffix("/intake") {
                pages.withLock { $0 += 1 }
                let offset = request.query.first { $0.0 == "offset" }.flatMap { Int($0.1) } ?? 0
                let rows = (offset ..< min(offset + 30, 100)).map {
                    #"{"id":"i\#($0)","takenAt":"2026-12-01T07:00:00.000Z","skipped":false,"scheduledFor":"2026-12-01T07:00:00.000Z"}"#
                }
                json = #"{"events":[\#(rows.joined(separator: ","))],"meta":{"total":100,"limit":30,"offset":\#(offset)}}"#
            } else if request.path.hasSuffix("/dose-history"), hasLedger {
                json = #"{"from":"2026-11-19T00:00:00.000Z","to":"2026-12-19T00:00:00.000Z","rows":[]}"#
            } else if request.path.hasSuffix("/glp1") {
                json = #"{"doseChanges":[],"recentIntakes":[],"inventory":null}"#
            } else {
                throw HLError.unknown("not stubbed: \(request.path)")
            }
            return try JSONDecoder.hlDefault.decode(T.self, from: Data(json.utf8))
        }

        func sendVoid(_ request: APIRequest<EmptyPayload>) async throws {
            _ = try await send(request)
        }

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.unknown("not stubbed")
        }
    }

    private static func medication(glp1: Bool = false) -> Medication {
        Medication(
            id: "m1", name: glp1 ? "Trulicity 7.5 mg" : "Lisinopril", dose: "5 mg", treatmentClass: glp1 ? "GLP1" : nil,
            schedule: MedicationSchedule(times: [TimeOfDay(hour: 8, minute: 0)])
        )
    }

    private func open(_ medication: Medication, hasLedger: Bool) async throws -> (store: MedicationDetailStore, api: PagedAPI) {
        let api = PagedAPI(hasLedger: hasLedger)
        let repo = try MedicationsRepository(api: api, outbox: OutboxQueue(inMemory: true))
        let store = MedicationDetailStore(medication: medication, repo: repo)
        await store.load()
        return (store, api)
    }

    @Test("a tablet with the server's ledger reads one page, and the next one on demand")
    func tablet() async throws {
        let (store, api) = try await open(Self.medication(), hasLedger: true)
        #expect(api.pagesRead == 1)
        #expect(store.doseHistory != nil)
        #expect(store.hasMoreIntakes)
        await store.loadMoreIntakes()
        #expect(api.pagesRead == 2)
        #expect(store.intakes.count == 60)
    }

    @Test("an injection and an older server still read every page")
    func whole() async throws {
        #expect(try await open(Self.medication(glp1: true), hasLedger: true).store.intakes.count == 100)
        #expect(try await open(Self.medication(), hasLedger: false).store.intakes.count == 100)
    }
}
