// swiftlint:disable force_unwrapping
import Foundation
@testable import HealthLog
import Synchronization
import Testing

/// **#231 — the opened receipt reaches the server soon.**
///
/// Server 1.51 shows "opened on the device" on the admin's relay test once
/// `openedAlert` on `GET /api/sync/state` covers it. A tap on a verified relay
/// notification and a foreground start a quiet report; it sends only what the
/// server has not seen, one at a time, and leaves the footer's phase machine
/// alone (it never goes through ``SyncStateStore``).
@Suite("Relay receipts: reported soon after a tap or a foreground", .serialized, .mockURLSession)
@MainActor
struct RelayReceiptReportTests {
    let directory: URL
    let group: UserDefaults
    let defaults: UserDefaults
    /// The suite the repository remembers its reported receipts in.
    let reportedSuite = "receipt.tests.reported.\(UUID().uuidString)"
    let now = Date(timeIntervalSince1970: 1_795_000_000)

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("receipt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        group = try #require(UserDefaults(suiteName: "receipt.tests.group.\(UUID().uuidString)"))
        defaults = try #require(UserDefaults(suiteName: "receipt.tests.\(UUID().uuidString)"))
    }

    var ledger: RelayOpenedLedger {
        RelayOpenedLedger(url: directory.appendingPathComponent("opened.json"))
    }

    /// Every `/api/sync/state` the transport saw, with its query and device header.
    final class Requests: Sendable {
        private let storage = Mutex<[URLRequest]>([])
        func append(_ request: URLRequest) {
            storage.withLock { $0.append(request) }
        }

        var all: [URLRequest] {
            storage.withLock { $0 }
        }

        func reset() {
            storage.withLock { $0 = [] }
        }
    }

    /// A clock the test moves.
    final class Clock: Sendable {
        private let value: Mutex<Date>
        init(_ date: Date) {
            value = Mutex(date)
        }

        var now: Date {
            value.withLock { $0 }
        }

        func advance(_ seconds: TimeInterval) {
            value.withLock { $0 = $0.addingTimeInterval(seconds) }
        }
    }

    func install(_ requests: Requests, status: Int = 200) {
        MockURLProtocol.install { req in
            requests.append(req)
            let body = Data(#"""
            {"data":{
              "userId":"usr","timezone":"Europe/Berlin",
              "lastSyncedAt":null,"serverNow":"2026-12-10T10:00:00Z",
              "measurements":{"lastUpdatedAt":null,"liveCount":0,"tombstonedCount":0}
            },"error":null}
            """#.utf8)
            return (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, status == 200 ? body : Data())
        }
    }

    func makeRepo(clock: Clock = Clock(Date()), settle: Duration = .zero) -> SyncStateRepository {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.1",
            buildNumber: "1"
        )
        let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        let ledger = ledger
        return SyncStateRepository(
            api: api,
            receiptQuery: { RelayReceiptQuery.items(ledger: ledger, envelopeMode: true) },
            reportedDefaults: UserDefaults(suiteName: reportedSuite),
            sleep: { _ in
                if settle > .zero { try? await Task.sleep(for: settle) }
            },
            now: { clock.now }
        )
    }

    func recordAlert(_ index: Int, type: String = RelayTemplate.relayTest) {
        ledger.record(.init(
            requestId: "req-\(index)",
            envelopeId: RelayTestSealer.ulid(index),
            type: type,
            pushClass: .alert,
            target: nil,
            openedAt: now
        ))
    }

    func query(_ request: URLRequest) -> [String: String] {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { _, last in last })
    }

    func makeStore() -> PushRelayStore {
        RelayEnvelopeMode.set(true, defaults: group)
        return PushRelayStore(
            api: nil,
            keyring: RelayKeyring(store: InMemoryKeychain()),
            defaults: defaults,
            appGroupDefaults: group,
            ledger: ledger,
            replayStore: RelayMemoryReplayStore(),
            accountKey: { "acct" },
            clock: { now }
        )
    }

    final class TaskBox {
        var task: Task<Void, Never>?
    }

    @Test("a tap on RELAY_TEST sends exactly one handshake, with openedAlert and the device id")
    func tapOnRelayTest() async {
        let requests = Requests()
        install(requests)
        let repo = makeRepo()
        let store = makeStore()
        let box = TaskBox()
        store.reportReceipts = { box.task = Task { await repo.reportPendingReceipts() } }
        recordAlert(1)

        #expect(store.allowsTap(
            requestIdentifier: "req-1",
            isRemote: true,
            userInfo: [RelayNotificationRebuilder.verifiedKey: RelayTestSealer.ulid(1)]
        ))
        await box.task?.value

        let sent = requests.all.filter { $0.url?.path == "/api/sync/state" }
        #expect(sent.count == 1)
        #expect(query(sent[0])["openedAlert"] == RelayTestSealer.ulid(1))
        #expect(sent[0].value(forHTTPHeaderField: "X-Device-Id")?.isEmpty == false)
        #expect(await !repo.hasPendingReceipts)
    }

    @Test("an unverified tap starts no report")
    func unverifiedTap() {
        let store = makeStore()
        let box = TaskBox()
        store.reportReceipts = { box.task = Task {} }
        recordAlert(1)
        #expect(!store.allowsTap(requestIdentifier: "req-1", isRemote: true))
        #expect(box.task == nil)
    }

    @Test("a foreground without a new receipt sends nothing")
    func foregroundWithoutNewReceipt() async {
        let requests = Requests()
        install(requests)
        let repo = makeRepo()

        // Nothing opened yet: nothing to report.
        await repo.reportPendingReceipts()
        #expect(requests.all.isEmpty)

        // Opened and reported once.
        recordAlert(1)
        await repo.reportPendingReceipts()
        #expect(requests.all.count == 1)

        // The next foreground: the server has it already.
        requests.reset()
        await repo.reportPendingReceipts()
        #expect(requests.all.isEmpty)

        // The memory survives a new repository (the next launch).
        await makeRepo().reportPendingReceipts()
        #expect(requests.all.isEmpty)
        #expect(ForegroundPassPlan.legCount(mentioning: .relayReceipts) == 1)
    }

    @Test("a receipt an ordinary handshake carried is not sent again")
    func carriedByHandshake() async throws {
        let requests = Requests()
        install(requests)
        let repo = makeRepo()
        recordAlert(1)
        _ = try await repo.handshake()
        await repo.reportPendingReceipts()
        #expect(requests.all.count == 1)
    }

    @Test("two quick events make one request")
    func twoQuickEvents() async {
        let requests = Requests()
        install(requests)
        let repo = makeRepo(settle: .milliseconds(100))
        recordAlert(1)
        async let tap: Void = repo.reportPendingReceipts()
        async let foreground: Void = repo.reportPendingReceipts()
        _ = await (tap, foreground)
        #expect(requests.all.count == 1)
    }

    @Test("a handshake the same event started carries the receipt; the report adds none")
    func handshakeOfTheSameEvent() async throws {
        let requests = Requests()
        install(requests)
        let repo = makeRepo(settle: .milliseconds(100))
        recordAlert(1)
        async let freshness = repo.handshake()
        async let report: Void = repo.reportPendingReceipts()
        _ = try await (freshness, report)
        #expect(requests.all.count == 1)
        #expect(query(requests.all[0])["openedAlert"] == RelayTestSealer.ulid(1))
    }

    @Test("a failed report holds the next one back for a while")
    func failureBackoff() async {
        let requests = Requests()
        install(requests, status: 500)
        let clock = Clock(now)
        let repo = makeRepo(clock: clock)
        recordAlert(1)
        // One report; the client's own retries of a 5xx belong to it.
        await repo.reportPendingReceipts()
        let firstReport = requests.all.count
        #expect(firstReport >= 1)
        await repo.reportPendingReceipts()
        #expect(requests.all.count == firstReport)
        clock.advance(SyncStateRepository.reportBackoff + 1)
        install(requests)
        await repo.reportPendingReceipts()
        #expect(requests.all.count == firstReport + 1)
        #expect(await !repo.hasPendingReceipts)
    }
}
