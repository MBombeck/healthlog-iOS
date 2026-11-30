import Foundation
@testable import HealthLog
import Testing

// #193 (server 1.50.0) — the emergency card in Apple Wallet: decoding,
// gating, the replace decision, and the store over a fake transport and a
// fake PassKit.

// MARK: - Fixtures

enum WalletJSON {
    static func passJSON(
        state: String = "live",
        changed: String = "2026-11-20T10:00:00.000Z",
        fields: String = #"["NAME","ALLERGIES"]"#
    ) -> String {
        """
        {"serialNumber":"ser-1","state":"\(state)","fields":\(fields),
         "createdAt":"2026-11-01T10:00:00.000Z","contentChangedAt":"\(changed)",
         "expiresAt":null,"voidedAt":null,"voidReason":null,"lastFetchedAt":null,
         "downloadPath":"/api/emergency-card/wallet/apple/pass"}
        """
    }

    static func apple(available: Bool = true, reason: String = "ok", pass: String = "null") -> String {
        """
        {"available":\(available),"reason":"\(reason)","signer":"relay",
         "passTypeIdentifier":"pass.dev.healthlog.emergency","canCreate":false,
         "createPath":"/emergency-card#wallet","consentTextVersion":null,"pass":\(pass)}
        """
    }

    static func decode<T: Decodable>(_: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }
}

func walletPass(
    state: EmergencyWalletPass.State = .live,
    changed: Date? = Date(timeIntervalSince1970: 2000)
) -> EmergencyWalletPass {
    EmergencyWalletPass(serialNumber: "ser-1", state: state, contentChangedAt: changed)
}

func walletApple(
    available: Bool = true,
    reason: EmergencyWalletApple.Reason = .ok,
    pass: EmergencyWalletPass? = nil
) -> EmergencyWalletApple {
    EmergencyWalletApple(available: available, reason: reason, passTypeIdentifier: "pass.dev.healthlog.emergency", pass: pass)
}

let walletOrigin = URL(string: "https://health.example.org")

// MARK: - Decoding

@Suite("Emergency wallet decoding (#193)")
struct EmergencyWalletDecodingTests {
    @Test("The 1.50 block decodes, NAME included")
    func decodesBlock() throws {
        let me = try WalletJSON.decode(
            AuthMeEmergencyCard.self,
            #"{"id":"u1","emergencyCard":{"wallet":{"apple":"# + WalletJSON.apple(pass: WalletJSON.passJSON()) + "}}}"
        )
        let apple = try #require(me.apple)
        #expect(apple.available)
        #expect(apple.reason == .ok)
        #expect(apple.passTypeIdentifier == "pass.dev.healthlog.emergency")
        #expect(apple.createPath == "/emergency-card#wallet")
        let pass = try #require(apple.pass)
        #expect(pass.fields == [.name, .allergies])
        #expect(pass.state == .live)
        #expect(pass.contentChangedAt == EmergencyWalletDate.parse("2026-11-20T10:00:00Z"))
    }

    @Test("Unknown field, state, reason and void reason land on unknown")
    func unknownValuesAreTolerated() throws {
        let passJSON = WalletJSON.passJSON(state: "suspended", fields: #"["NAME","SHOE_SIZE"]"#)
            .replacingOccurrences(of: #""voidReason":null"#, with: #""voidReason":"moon_phase""#)
        let decoded = try WalletJSON.decode(
            EmergencyWalletApple.self,
            WalletJSON.apple(available: false, reason: "brand_new", pass: passJSON)
        )
        #expect(decoded.reason == .unknown)
        let pass = try #require(decoded.pass)
        #expect(pass.state == .unknown)
        #expect(pass.fields == [.name, .unknown])
        #expect(pass.voidReason == .unknown)
    }

    @Test("Each published reason decodes to its own case")
    func publishedReasons() throws {
        let expected: [String: EmergencyWalletApple.Reason] = [
            "ok": .ok, "signer_off": .signerOff, "relay_not_ready": .relayNotReady,
            "no_https_origin": .noHttpsOrigin, "api_disabled": .apiDisabled, "not_allowed": .notAllowed
        ]
        for (wire, reason) in expected {
            #expect(try WalletJSON.decode(EmergencyWalletApple.self, WalletJSON.apple(reason: wire)).reason == reason)
        }
    }

    @Test("A 1.49 answer without the block, and a null block, read as no block")
    func olderServer() throws {
        #expect(try WalletJSON.decode(AuthMeEmergencyCard.self, #"{"id":"u1","modules":{}}"#).apple == nil)
        #expect(try WalletJSON.decode(AuthMeEmergencyCard.self, #"{"id":"u1","emergencyCard":null}"#).apple == nil)
        #expect(try WalletJSON.decode(AuthMeEmergencyCard.self, #"{"emergencyCard":{"wallet":7}}"#).apple == nil)
    }

    @Test("A pass the build cannot read costs only the pass, not the block")
    func brokenPassIsNoPass() throws {
        let decoded = try WalletJSON.decode(EmergencyWalletApple.self, WalletJSON.apple(pass: #"{"state":"live"}"#))
        #expect(decoded.available)
        #expect(decoded.pass == nil)
    }

    @Test("The managed-profile route's status object decodes")
    func statusAnswer() throws {
        let answer = try WalletJSON.decode(EmergencyWalletStatusAnswer.self, #"{"apple":"# + WalletJSON.apple() + "}")
        #expect(answer.apple?.available == true)
    }

    @Test("The download answer reads the version header, 404 and 503 with Retry-After")
    func downloadAnswer() throws {
        let url = try #require(URL(string: "https://h.example/api/emergency-card/wallet/apple/pass"))
        func response(_ status: Int, _ headers: [String: String]) throws -> HTTPURLResponse {
            try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
        }
        let bytes = Data([1, 2, 3])
        #expect(try EmergencyWalletRepository.answer(data: bytes, response: response(200, ["HL-Wallet-State": "voided"]))
            == .pass(bytes, state: .voided))
        #expect(try EmergencyWalletRepository.answer(data: bytes, response: response(200, [:])) == .pass(bytes, state: .live))
        #expect(try EmergencyWalletRepository.answer(data: Data(), response: response(404, [:])) == .gone)
        #expect(try EmergencyWalletRepository.answer(data: Data(), response: response(503, ["Retry-After": "120"]))
            == .signerUnavailable(retryAfter: 120))
        #expect(try EmergencyWalletRepository.answer(data: Data(), response: response(503, ["Retry-After": "soon"]))
            == .signerUnavailable(retryAfter: 60))
    }
}

// MARK: - Gating

@Suite("Emergency wallet gating (#193)")
struct EmergencyWalletGatingTests {
    @Test("Without the features key nothing shows, whatever the block says")
    func featureKeyGates() {
        let block = walletApple(pass: walletPass())
        #expect(EmergencyWalletPolicy.presentation(apple: block, featureOpen: false, origin: walletOrigin) == .hidden)
        #expect(EmergencyWalletPolicy.presentation(apple: nil, featureOpen: true, origin: walletOrigin) == .hidden)
    }

    @Test("Unavailable without a pass shows nothing (not_allowed included)")
    func unavailableWithoutPass() {
        for reason: EmergencyWalletApple.Reason in [.signerOff, .relayNotReady, .noHttpsOrigin, .apiDisabled, .notAllowed, .unknown] {
            let block = walletApple(available: false, reason: reason)
            #expect(EmergencyWalletPolicy.presentation(apple: block, featureOpen: true, origin: walletOrigin) == .hidden)
        }
    }

    @Test("Available without a pass: Create on the web, on the instance origin")
    func createOnWeb() throws {
        let shown = EmergencyWalletPolicy.presentation(apple: walletApple(), featureOpen: true, origin: walletOrigin)
        let expected = try #require(URL(string: "https://health.example.org/emergency-card#wallet"))
        #expect(shown == .createOnWeb(expected))
        let subpath = URL(string: "https://example.org/healthlog/")
        #expect(EmergencyWalletPolicy.createURL(origin: subpath, path: "/emergency-card#wallet")?.absoluteString
            == "https://example.org/healthlog/emergency-card#wallet")
        #expect(EmergencyWalletPolicy.createURL(origin: URL(string: "http://health.example.org"), path: "/emergency-card#wallet") == nil)
    }

    @Test("A pass shows with the reason note when the server cannot make passes now")
    func passWithNote() {
        let live = walletPass()
        #expect(EmergencyWalletPolicy.presentation(apple: walletApple(pass: live), featureOpen: true, origin: walletOrigin)
            == .pass(live, passTypeIdentifier: "pass.dev.healthlog.emergency", note: nil))
        #expect(EmergencyWalletPolicy.presentation(
            apple: walletApple(available: false, reason: .relayNotReady, pass: live),
            featureOpen: true,
            origin: walletOrigin
        ) == .pass(live, passTypeIdentifier: "pass.dev.healthlog.emergency", note: .relayNotReady))
    }

    @Test("A pass without a Pass Type ID cannot be looked up and stays hidden")
    func passWithoutTypeIdentifier() {
        let block = EmergencyWalletApple(available: true, reason: .ok, passTypeIdentifier: nil, pass: walletPass())
        #expect(EmergencyWalletPolicy.presentation(apple: block, featureOpen: true, origin: walletOrigin) == .hidden)
    }

    @Test("The record on screen: owner, guardian of a managed profile, anybody else")
    func recordFromGrant() {
        #expect(EmergencyWalletRecord.from(active: nil) == .owner)
    }

    @Test("The Wallet routes take the guardian's record selector")
    func routeClass() {
        #expect(APIClient.recordRoute(for: "/api/emergency-card/wallet/apple/pass") == .guardianRecord)
        #expect(APIClient.recordRoute(for: "/api/emergency-card/wallet/apple") == .guardianRecord)
        #expect(APIClient.recordRoute(for: "/api/record-settings") == .guardianRecord)
    }

    @Test("The features key is a known key")
    func knownKey() {
        #expect(ServerFeatureKeys.joined(["profile.emergency-card-apple-wallet"]) == "profile.emergency-card-apple-wallet")
    }
}

// MARK: - Replace decision

@Suite("Emergency wallet replace decision (#193)")
struct EmergencyWalletReplaceDecisionTests {
    private let older = Date(timeIntervalSince1970: 1000)
    private let newer = Date(timeIntervalSince1970: 3000)

    @Test("Live: replace only when the server's version is newer than the stored one")
    func live() {
        let live = walletPass()
        #expect(EmergencyWalletPolicy.sync(pass: live, installed: true, storedChangedAt: older, askedRemoval: false)
            == .init(replace: true, askRemoval: false))
        #expect(EmergencyWalletPolicy.sync(pass: live, installed: true, storedChangedAt: newer, askedRemoval: false) == .nothing)
        #expect(EmergencyWalletPolicy.sync(pass: live, installed: true, storedChangedAt: live.contentChangedAt, askedRemoval: false)
            == .nothing)
        // Added on the web: the app stored nothing yet and replaces once.
        #expect(EmergencyWalletPolicy.sync(pass: live, installed: true, storedChangedAt: nil, askedRemoval: false)
            == .init(replace: true, askRemoval: false))
    }

    @Test("Not in Wallet: never touched, adding takes a tap")
    func notInstalled() {
        for state: EmergencyWalletPass.State in [.live, .voided, .expired, .unknown] {
            #expect(EmergencyWalletPolicy.sync(
                pass: walletPass(state: state),
                installed: false,
                storedChangedAt: older,
                askedRemoval: false
            )
                == .nothing)
        }
    }

    @Test("Voided: replace with the withdrawn version and ask once")
    func voided() {
        let voided = walletPass(state: .voided)
        #expect(EmergencyWalletPolicy.sync(pass: voided, installed: true, storedChangedAt: older, askedRemoval: false)
            == .init(replace: true, askRemoval: true))
        #expect(EmergencyWalletPolicy.sync(pass: voided, installed: true, storedChangedAt: newer, askedRemoval: false)
            == .init(replace: false, askRemoval: true))
        #expect(EmergencyWalletPolicy.sync(pass: voided, installed: true, storedChangedAt: newer, askedRemoval: true) == .nothing)
    }

    @Test("Expired, unknown, and an unreadable time: nothing")
    func nothingElse() {
        #expect(EmergencyWalletPolicy.sync(pass: walletPass(state: .expired), installed: true, storedChangedAt: older, askedRemoval: false)
            == .nothing)
        #expect(EmergencyWalletPolicy.sync(pass: walletPass(state: .unknown), installed: true, storedChangedAt: older, askedRemoval: false)
            == .nothing)
        #expect(EmergencyWalletPolicy.sync(pass: walletPass(changed: nil), installed: true, storedChangedAt: older, askedRemoval: false)
            == .nothing)
    }
}

// MARK: - Store over fakes

final class FakeWalletTransport: EmergencyWalletTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _status: Result<EmergencyWalletApple?, Error>
    private var _downloads: [Result<EmergencyWalletPassDownload, Error>]
    private var _statusCalls = 0
    private var _downloadCalls = 0
    private var _records: [EmergencyWalletRecord] = []

    init(status: Result<EmergencyWalletApple?, Error>, downloads: [Result<EmergencyWalletPassDownload, Error>] = []) {
        _status = status
        _downloads = downloads
    }

    var statusCalls: Int {
        lock.withLock { _statusCalls }
    }

    var downloadCalls: Int {
        lock.withLock { _downloadCalls }
    }

    var records: [EmergencyWalletRecord] {
        lock.withLock { _records }
    }

    func setStatus(_ status: Result<EmergencyWalletApple?, Error>) {
        lock.withLock { _status = status }
    }

    func status(for record: EmergencyWalletRecord) async throws -> EmergencyWalletApple? {
        let result = lock.withLock {
            _statusCalls += 1
            _records.append(record)
            return _status
        }
        return try result.get()
    }

    private var _dismissCalls = 0
    private var _dismissResult: Result<Void, Error> = .success(())

    var dismissCalls: Int {
        lock.withLock { _dismissCalls }
    }

    func setDismissResult(_ result: Result<Void, Error>) {
        lock.withLock { _dismissResult = result }
    }

    func dismissRelayHint() async throws {
        let result = lock.withLock {
            _dismissCalls += 1
            return _dismissResult
        }
        try result.get()
    }

    private var _readyDismissCalls = 0

    var readyDismissCalls: Int {
        lock.withLock { _readyDismissCalls }
    }

    func dismissReadyPush() async throws {
        lock.withLock { _readyDismissCalls += 1 }
    }

    func downloadPass(path _: String) async throws -> EmergencyWalletPassDownload {
        let next = lock.withLock {
            _downloadCalls += 1
            return _downloads.isEmpty ? Result<EmergencyWalletPassDownload, Error>.failure(HLError.offline) : _downloads.removeFirst()
        }
        return try next.get()
    }
}

@MainActor
final class FakeWalletLibrary: EmergencyWalletLibrary {
    var canAddPasses = true
    var installedSerials: Set<String> = []
    var replaced: [Data] = []
    var removed: [String] = []
    var prepared: [Data] = []
    var replaceResult = true

    func installedPass(typeIdentifier _: String, serialNumber: String) -> InstalledWalletPass? {
        installedSerials.contains(serialNumber) ? InstalledWalletPass(passURL: URL(string: "shoebox://card/\(serialNumber)")) : nil
    }

    func prepare(_ data: Data, summary: EmergencyWalletPass) throws -> PreparedWalletPass {
        prepared.append(data)
        return PreparedWalletPass(pass: nil, summary: summary)
    }

    func replace(with data: Data) throws -> Bool {
        replaced.append(data)
        return replaceResult
    }

    func remove(typeIdentifier _: String, serialNumber: String) {
        removed.append(serialNumber)
        installedSerials.remove(serialNumber)
    }
}

final class WalletSleepRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _waits: [TimeInterval] = []
    var waits: [TimeInterval] {
        lock.withLock { _waits }
    }

    func record(_ seconds: TimeInterval) {
        lock.withLock { _waits.append(seconds) }
    }
}

@MainActor
@Suite("Emergency wallet store (#193)")
struct EmergencyWalletStoreTests {
    let defaults: UserDefaults
    let ledger: EmergencyWalletLedger
    let library = FakeWalletLibrary()
    let sleeps = WalletSleepRecorder()
    let clock = Date(timeIntervalSince1970: 10000)

    init() throws {
        defaults = try #require(UserDefaults(suiteName: "wallet-tests-\(UUID().uuidString)"))
        ledger = EmergencyWalletLedger(defaults: defaults)
    }

    func store(
        _ transport: FakeWalletTransport,
        featureOpen: Bool = true,
        stateOpen: Bool = false,
        record: EmergencyWalletRecord = .owner
    ) -> EmergencyWalletStore {
        let sleeps = sleeps
        let now = clock
        return EmergencyWalletStore(
            transport: transport,
            library: library,
            ledger: ledger,
            featureOpen: { featureOpen },
            stateOpen: { stateOpen },
            record: { record },
            origin: { walletOrigin },
            now: { now },
            sleep: { sleeps.record($0) }
        )
    }

    @Test("Update path: without the features key the store asks nothing and changes nothing")
    func updatePathWithoutKey() async {
        library.installedSerials = ["ser-1"]
        ledger.recordInstalled(serial: "ser-1", contentChangedAt: Date(timeIntervalSince1970: 1))
        let transport = FakeWalletTransport(
            status: .success(walletApple(pass: walletPass())),
            downloads: [.success(.pass(Data([9]), state: .live))]
        )
        let sut = store(transport, featureOpen: false)
        await sut.refresh()
        #expect(sut.presentation == .hidden)
        #expect(transport.statusCalls == 0)
        #expect(transport.downloadCalls == 0)
        #expect(library.replaced.isEmpty)
        #expect(ledger.contentChangedAt(serial: "ser-1") == Date(timeIntervalSince1970: 1))
    }

    @Test("A server without the block (older or rendered without a request) shows nothing")
    func noBlock() async {
        let transport = FakeWalletTransport(status: .success(nil))
        let sut = store(transport)
        await sut.refresh()
        #expect(sut.presentation == .hidden)
        #expect(transport.downloadCalls == 0)
    }

    @Test("Installed and newer on the server: replaced on refresh, the version stored")
    func replacesNewer() async {
        library.installedSerials = ["ser-1"]
        ledger.recordInstalled(serial: "ser-1", contentChangedAt: Date(timeIntervalSince1970: 1000))
        let transport = FakeWalletTransport(
            status: .success(walletApple(pass: walletPass())),
            downloads: [.success(.pass(Data([7]), state: .live))]
        )
        let sut = store(transport)
        await sut.refresh()
        #expect(library.replaced == [Data([7])])
        #expect(ledger.contentChangedAt(serial: "ser-1") == Date(timeIntervalSince1970: 2000))
        #expect(sut.installed != nil)
        // The same version again: no second download.
        await sut.refresh()
        #expect(transport.downloadCalls == 1)
    }

    @Test("Not in Wallet: refresh never downloads; the tap does, and the sheet's close stores the version")
    func addOnlyOnTap() async {
        let transport = FakeWalletTransport(
            status: .success(walletApple(pass: walletPass())),
            downloads: [.success(.pass(Data([5]), state: .live))]
        )
        let sut = store(transport)
        await sut.refresh()
        #expect(transport.downloadCalls == 0)
        #expect(sut.installed == nil)
        await sut.addTapped()
        #expect(library.prepared == [Data([5])])
        #expect(sut.preparedAdd != nil)
        // The person added it.
        library.installedSerials = ["ser-1"]
        sut.addSheetFinished()
        #expect(sut.preparedAdd == nil)
        #expect(sut.installed != nil)
        #expect(ledger.contentChangedAt(serial: "ser-1") == Date(timeIntervalSince1970: 2000))
    }

    @Test("A cancelled add sheet stores nothing")
    func cancelledAdd() async {
        let transport = FakeWalletTransport(
            status: .success(walletApple(pass: walletPass())),
            downloads: [.success(.pass(Data([5]), state: .live))]
        )
        let sut = store(transport)
        await sut.refresh()
        await sut.addTapped()
        sut.addSheetFinished()
        #expect(sut.installed == nil)
        #expect(ledger.contentChangedAt(serial: "ser-1") == nil)
    }

    @Test("Offline add fails gracefully with a notice")
    func offlineAdd() async {
        let transport = FakeWalletTransport(status: .success(walletApple(pass: walletPass())), downloads: [.failure(HLError.offline)])
        let sut = store(transport)
        await sut.refresh()
        await sut.addTapped()
        #expect(sut.notice == .downloadFailed)
        #expect(sut.preparedAdd == nil)
        #expect(sut.isWorking == false)
    }

    @Test("Voided: replaced with the withdrawn version, then asked once; yes removes it")
    func voidedReplaceThenAsk() async {
        library.installedSerials = ["ser-1"]
        ledger.recordInstalled(serial: "ser-1", contentChangedAt: Date(timeIntervalSince1970: 1000))
        let transport = FakeWalletTransport(
            status: .success(walletApple(pass: walletPass(state: .voided))),
            downloads: [.success(.pass(Data([3]), state: .voided))]
        )
        let sut = store(transport)
        await sut.refresh()
        #expect(library.replaced == [Data([3])])
        #expect(sut.removalPrompt?.serialNumber == "ser-1")
        sut.answerRemoval(remove: true)
        #expect(library.removed == ["ser-1"])
        #expect(sut.installed == nil)
        #expect(sut.removalPrompt == nil)
    }

    @Test("Voided and declined: asked once only")
    func voidedAskedOnce() async {
        library.installedSerials = ["ser-1"]
        ledger.recordInstalled(serial: "ser-1", contentChangedAt: Date(timeIntervalSince1970: 1000))
        let transport = FakeWalletTransport(
            status: .success(walletApple(pass: walletPass(state: .voided))),
            downloads: [.success(.pass(Data([3]), state: .voided))]
        )
        let sut = store(transport)
        await sut.refresh()
        sut.answerRemoval(remove: false)
        #expect(library.removed.isEmpty)
        await sut.refresh()
        #expect(sut.removalPrompt == nil)
        #expect(transport.downloadCalls == 1)
    }

    @Test("Expired: nothing is downloaded or asked")
    func expired() async {
        library.installedSerials = ["ser-1"]
        let transport = FakeWalletTransport(status: .success(walletApple(pass: walletPass(state: .expired))))
        let sut = store(transport)
        await sut.refresh()
        #expect(transport.downloadCalls == 0)
        #expect(sut.removalPrompt == nil)
    }

    @Test("503: keeps the installed pass, waits Retry-After, holds further tries until then")
    func signerUnavailable() async {
        library.installedSerials = ["ser-1"]
        ledger.recordInstalled(serial: "ser-1", contentChangedAt: Date(timeIntervalSince1970: 1000))
        let transport = FakeWalletTransport(
            status: .success(walletApple(pass: walletPass())),
            downloads: [.success(.signerUnavailable(retryAfter: 120)), .success(.pass(Data([8]), state: .live))]
        )
        let sut = store(transport)
        await sut.refresh()
        #expect(library.replaced.isEmpty)
        #expect(sut.installed != nil)
        #expect(ledger.retryNotBefore == clock.addingTimeInterval(120))
        // The scheduled retry runs after the wait; the clock in this test
        // never passes the hold, so it downloads nothing more.
        for _ in 0 ..< 20 where sleeps.waits.isEmpty {
            await Task.yield()
        }
        #expect(sleeps.waits == [120])
        await sut.refresh()
        #expect(transport.downloadCalls == 1)
    }

    @Test("503 on the tap says so and adds nothing")
    func signerUnavailableOnTap() async {
        let transport = FakeWalletTransport(
            status: .success(walletApple(pass: walletPass())),
            downloads: [.success(.signerUnavailable(retryAfter: 60))]
        )
        let sut = store(transport)
        await sut.refresh()
        await sut.addTapped()
        #expect(sut.notice == .signerUnavailable)
        #expect(sut.preparedAdd == nil)
    }

    @Test("404: the pass is gone on the server; bookkeeping goes, the card reads the server again, Wallet keeps the pass")
    func goneOnServer() async {
        library.installedSerials = ["ser-1"]
        ledger.recordInstalled(serial: "ser-1", contentChangedAt: Date(timeIntervalSince1970: 1000))
        let transport = FakeWalletTransport(status: .success(walletApple(pass: walletPass())), downloads: [.success(.gone)])
        let sut = store(transport)
        transport.setStatus(.success(walletApple(pass: walletPass())))
        await sut.refresh()
        #expect(ledger.contentChangedAt(serial: "ser-1") == nil)
        #expect(transport.statusCalls == 2)
        #expect(library.removed.isEmpty)
    }

    @Test("404 on the tap: the card follows the server's new answer")
    func goneOnTap() async throws {
        let transport = FakeWalletTransport(status: .success(walletApple(pass: walletPass())), downloads: [.success(.gone)])
        let sut = store(transport)
        await sut.refresh()
        transport.setStatus(.success(walletApple()))
        await sut.addTapped()
        let expected = try #require(URL(string: "https://health.example.org/emergency-card#wallet"))
        #expect(sut.presentation == .createOnWeb(expected))
    }

    @Test("A failed status read keeps what the card showed")
    func failedRead() async {
        let transport = FakeWalletTransport(status: .success(walletApple(pass: walletPass())))
        let sut = store(transport)
        await sut.refresh()
        transport.setStatus(.failure(HLError.offline))
        await sut.refresh()
        #expect(sut.presentation == .pass(walletPass(), passTypeIdentifier: "pass.dev.healthlog.emergency", note: nil))
    }

    @Test("Managed profile: the guardian's record is what the status is read for")
    func guardianRecord() async {
        let transport = FakeWalletTransport(status: .success(walletApple()))
        let sut = store(transport, record: .guardian)
        await sut.refresh()
        #expect(transport.records == [.guardian])
    }

    @Test("The bytes are never stored: the ledger holds only serial, time and the asked flag")
    func noPassBytes() async throws {
        library.installedSerials = ["ser-1"]
        let transport = FakeWalletTransport(
            status: .success(walletApple(pass: walletPass())),
            downloads: [.success(.pass(Data(repeating: 0xAB, count: 64), state: .live))]
        )
        let sut = store(transport)
        await sut.refresh()
        let stored = try #require(defaults.data(forKey: EmergencyWalletLedger.defaultsKey))
        #expect(stored.count < 200)
        #expect(stored.range(of: Data(repeating: 0xAB, count: 8)) == nil)
    }
}

// MARK: - Repository over a scripted client

@Suite("Emergency wallet repository (#193)")
struct EmergencyWalletRepositoryTests {
    @Test("Owner reads /api/auth/me, a guardian the record route, anybody else nothing")
    func statusRoutes() async throws {
        let api = ScriptedDocumentsAPI()
        let paths = WalletPathLog()
        api.route = { _, path, _ in
            paths.append(path)
            if path == "/api/auth/me" { return AuthMeEmergencyCard(apple: walletApple()) }
            return try JSONDecoder().decode(EmergencyWalletStatusAnswer.self, from: Data(#"{"apple":null}"#.utf8))
        }
        let repo = EmergencyWalletRepository(api: api)
        #expect(try await repo.status(for: .owner)?.available == true)
        #expect(try await repo.status(for: .guardian) == nil)
        #expect(try await repo.status(for: .other) == nil)
        #expect(paths.all == ["/api/auth/me", "/api/emergency-card/wallet/apple"])
    }

    @Test("A client without the raw download maps 404 and 503 from its errors")
    func fallbackErrors() async throws {
        let api = ScriptedDocumentsAPI()
        api.route = { _, _, _ in throw HLError.server(status: 503, code: "emergency-card.wallet.signer_unavailable", message: "x") }
        let repo = EmergencyWalletRepository(api: api)
        #expect(try await repo.downloadPass(path: "/api/emergency-card/wallet/apple/pass") == .signerUnavailable(retryAfter: 60))
        api.route = { _, _, _ in throw HLError.server(status: 404, code: "emergency-card.wallet.none", message: "x") }
        #expect(try await repo.downloadPass(path: "/api/emergency-card/wallet/apple/pass") == .gone)
    }
}

final class WalletPathLog: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []
    var all: [String] {
        lock.withLock { paths }
    }

    func append(_ path: String) {
        lock.withLock { paths.append(path) }
    }
}
