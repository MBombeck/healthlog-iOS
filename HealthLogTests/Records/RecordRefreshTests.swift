import Foundation
@testable import HealthLog
import Synchronization
import Testing

// swiftlint:disable force_unwrapping

/// A dose or an exam opened from a search hit or a related row (#289): its
/// page reads the record itself, so a list that is older than the record, or
/// was never read, neither hides it nor calls it gone.
@Suite("Reading one record for its page", .serialized, .mockURLSession)
@MainActor
struct RecordRefreshTests {
    private typealias Answer = (status: Int, body: String)

    /// The fake server's answers by path; anything else is a refusal.
    private final class Server: Sendable {
        private let answers: Mutex<[String: Answer]>

        init(_ answers: [String: Answer]) {
            self.answers = Mutex(answers)
        }

        subscript(path: String) -> Answer {
            get { answers.withLock { $0[path] ?? RecordRefreshTests.refused } }
            set { answers.withLock { $0[path] = newValue } }
        }
    }

    private nonisolated static let refused: Answer = (400, #"{"data":null,"error":"x"}"#)
    private nonisolated static let doses = "/api/vaccinations"
    private nonisolated static let dose = "/api/vaccinations/flu"
    private nonisolated static let exams = "/api/imaging"
    private nonisolated static let exam = "/api/imaging/ex1"

    private nonisolated static let doseRow = #"{"id":"flu","occurredAt":"2026-10-14T12:00:00.000Z","antigenSlug":"influenza"}"#
    private nonisolated static let examRow = #"{"id":"ex1","modality":"CT","performedAt":"2026-11-20T00:00:00.000Z","documents":[]}"#

    private nonisolated static func ok(_ data: String) -> Answer {
        (200, #"{"data":\#(data),"error":null}"#)
    }

    private static func serve(_ answers: [String: Answer]) -> (server: Server, api: APIClient) {
        let server = Server(answers)
        MockURLProtocol.install { req in
            let answer = server[req.url?.path ?? ""]
            return (
                HTTPURLResponse(url: req.url!, statusCode: answer.status, httpVersion: nil, headerFields: nil)!,
                Data(answer.body.utf8)
            )
        }
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.1.0",
            buildNumber: "1"
        )
        return (server, APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock()))
    }

    private static func vaccinations(_ api: APIClient) -> VaccinationsStore {
        VaccinationsStore(repository: VaccinationsRepository(api: api), writesAllowed: { true })
    }

    // MARK: - Vaccinations

    @Test("a dose the loaded list does not have opens and joins the list")
    func doseMissingFromTheList() async {
        let (_, api) = Self.serve([
            Self.doses: Self.ok(#"{"vaccinations":[],"renewals":[]}"#),
            Self.dose: Self.ok(Self.doseRow)
        ])
        let store = Self.vaccinations(api)
        await store.load()
        #expect(store.hasLoaded)
        #expect(store.vaccination(id: "flu") == nil)
        #expect(await store.refresh(id: "flu") == .read)
        #expect(store.vaccinations.map(\.id) == ["flu"])
        // The list may come back from the cache without it; the page keeps it.
        await store.load(forceRevalidate: true)
        #expect(store.vaccinations.isEmpty)
        #expect(store.vaccination(id: "flu") != nil)
    }

    @Test("without a list the dose opens, and one row does not pass for the whole list")
    func doseWithoutAList() async {
        let (_, api) = Self.serve([Self.dose: Self.ok(Self.doseRow)])
        let store = Self.vaccinations(api)
        await store.load()
        #expect(!store.hasLoaded)
        #expect(await store.refresh(id: "flu") == .read)
        #expect(store.vaccination(id: "flu") != nil)
        #expect(store.isEmpty)
        store.clearOnLogout()
        #expect(store.vaccination(id: "flu") == nil)
    }

    @Test("only the server's 404 makes a dose gone; a failed read keeps what is known")
    func doseGoneOrFailed() async {
        let (server, api) = Self.serve([Self.doses: Self.ok(#"{"vaccinations":[\#(Self.doseRow)],"renewals":[]}"#)])
        let store = Self.vaccinations(api)
        #expect(await store.refresh(id: "flu") == .failed)
        #expect(store.vaccination(id: "flu") == nil)
        await store.load()
        #expect(await store.refresh(id: "flu") == .failed)
        #expect(store.vaccination(id: "flu") != nil)
        server[Self.dose] = (404, #"{"data":null,"error":"Vaccination not found"}"#)
        #expect(await store.refresh(id: "flu") == .gone)
        #expect(store.vaccination(id: "flu") == nil)
        #expect(store.isEmpty)
    }

    @Test("a dose opened without the list can be deleted; a refusal brings it back")
    func deletesWithoutAList() async throws {
        let (server, api) = Self.serve([Self.dose: Self.ok(Self.doseRow)])
        let store = Self.vaccinations(api)
        #expect(await store.refresh(id: "flu") == .read)
        let dose = try #require(store.vaccination(id: "flu"))
        server[Self.dose] = Self.refused
        #expect(await store.delete(dose) == false)
        #expect(store.vaccination(id: "flu") == dose)
        server[Self.dose] = Self.ok(#"{"deleted":true}"#)
        #expect(await store.delete(dose))
        #expect(store.vaccination(id: "flu") == nil)
    }

    // MARK: - Imaging

    @Test("an exam opens without the list; only imaging.notFound makes it gone")
    func examWithoutAList() async {
        let (server, api) = Self.serve([:])
        let store = ImagingStore(repository: ImagingRepository(api: api))
        #expect(await store.refresh(id: "ex1") == .failed)
        #expect(store.exam(id: "ex1") == nil)
        server[Self.exam] = Self.ok(Self.examRow)
        #expect(await store.refresh(id: "ex1") == .read)
        #expect(store.exam(id: "ex1") != nil)
        #expect(store.exams.isEmpty, "one row would pass for the whole list")
        #expect(store.lastError == nil)
        server[Self.exam] = (404, #"{"data":null,"error":"x","meta":{"errorCode":"imaging.notFound"}}"#)
        #expect(await store.refresh(id: "ex1") == .gone)
        #expect(store.exam(id: "ex1") == nil)
    }

    @Test("an exam the loaded list does not have joins it")
    func examMissingFromTheList() async {
        let (_, api) = Self.serve([Self.exams: Self.ok(#"{"exams":[]}"#), Self.exam: Self.ok(Self.examRow)])
        let store = ImagingStore(repository: ImagingRepository(api: api))
        await store.load()
        #expect(await store.refresh(id: "ex1") == .read)
        #expect(store.exams.map(\.id) == ["ex1"])
    }
}

// swiftlint:enable force_unwrapping
