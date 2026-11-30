import Foundation
@testable import HealthLog
import Testing

// Review finding 7 — the Wallet card hangs on the record on screen (the
// caller's own, or a managed profile). A change of the record cleared every
// other store but this one, and a run that started for one record answered
// for the next: the pass of one person on the card of another.

/// The record on screen, changed by the test as a profile switch would.
@MainActor
private final class WalletScreen {
    var record: EmergencyWalletRecord = .owner
    var recordID: String?
    var now = Date(timeIntervalSince1970: 10000)

    func show(_ record: EmergencyWalletRecord, id: String?) {
        self.record = record
        recordID = id
    }
}

/// Holds a request until the test lets it through.
private actor WalletGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters {
            waiter.resume()
        }
        waiters = []
    }
}

/// A server with one pass per record: the owner's `ser-own` and the managed
/// profile's `ser-kid`, each behind its own download path.
private final class ScopedWalletTransport: EmergencyWalletTransport, @unchecked Sendable {
    static let ownPath = "/api/emergency-card/wallet/apple/pass?own"
    static let kidPath = "/api/emergency-card/wallet/apple/pass?kid"

    private let lock = NSLock()
    private var _statusRecords: [EmergencyWalletRecord] = []
    private var _downloadPaths: [String] = []
    private var _statusGate: WalletGate?
    private var _downloadGate: WalletGate?
    private var _ownChanged = Date(timeIntervalSince1970: 2000)

    var statusRecords: [EmergencyWalletRecord] {
        lock.withLock { _statusRecords }
    }

    var downloadPaths: [String] {
        lock.withLock { _downloadPaths }
    }

    func holdStatus(at gate: WalletGate?) {
        lock.withLock { _statusGate = gate }
    }

    func holdDownload(at gate: WalletGate?) {
        lock.withLock { _downloadGate = gate }
    }

    func setOwnChanged(_ date: Date) {
        lock.withLock { _ownChanged = date }
    }

    func status(for record: EmergencyWalletRecord) async throws -> EmergencyWalletApple? {
        let (gate, ownChanged) = lock.withLock { () -> (WalletGate?, Date) in
            _statusRecords.append(record)
            return (_statusGate, _ownChanged)
        }
        await gate?.wait()
        let pass: EmergencyWalletPass? = switch record {
        case .owner:
            EmergencyWalletPass(serialNumber: "ser-own", state: .live, contentChangedAt: ownChanged, downloadPath: Self.ownPath)
        case .guardian:
            EmergencyWalletPass(
                serialNumber: "ser-kid",
                state: .live,
                contentChangedAt: Date(timeIntervalSince1970: 3000),
                downloadPath: Self.kidPath
            )
        case .other:
            nil
        }
        return walletApple(pass: pass)
    }

    func downloadPass(path: String) async throws -> EmergencyWalletPassDownload {
        let gate = lock.withLock { () -> WalletGate? in
            _downloadPaths.append(path)
            return _downloadGate
        }
        await gate?.wait()
        // The bytes name the record they belong to.
        return .pass(Data(path.utf8), state: .live)
    }

    func dismissRelayHint() async throws {}

    func dismissReadyPush() async throws {}
}

@MainActor
@Suite("Emergency wallet: the record on screen (review finding 7)")
struct EmergencyWalletRecordScopeTests {
    private let defaults: UserDefaults
    private let ledger: EmergencyWalletLedger
    private let library = FakeWalletLibrary()
    private let screen = WalletScreen()
    private let transport = ScopedWalletTransport()

    init() throws {
        defaults = try #require(UserDefaults(suiteName: "wallet-scope-\(UUID().uuidString)"))
        ledger = EmergencyWalletLedger(defaults: defaults)
    }

    private func makeStore() -> EmergencyWalletStore {
        let screen = screen
        return EmergencyWalletStore(
            transport: transport,
            library: library,
            ledger: ledger,
            featureOpen: { true },
            stateOpen: { false },
            record: { screen.record },
            recordID: { screen.recordID },
            origin: { walletOrigin },
            now: { screen.now },
            sleep: { _ in }
        )
    }

    private func serial(_ store: EmergencyWalletStore) -> String? {
        if case let .pass(pass, _, _, _) = store.presentation { return pass.serialNumber }
        return nil
    }

    /// Waits until `condition` holds (a request reached its gate).
    private func wait(until condition: () -> Bool) async {
        for _ in 0 ..< 2000 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test("A change of the record clears the card and its questions; the ledger and Wallet stay")
    func recordChangeClearsTheCard() async {
        library.installedSerials = ["ser-own"]
        ledger.recordInstalled(serial: "ser-own", contentChangedAt: Date(timeIntervalSince1970: 2000))
        ledger.recordAskedRemoval(serial: "ser-own")
        let sut = makeStore()
        await sut.refresh()
        #expect(serial(sut) == "ser-own")
        #expect(sut.installed != nil)
        sut.notice = .downloadFailed

        screen.show(.guardian, id: "kid")
        sut.clearOnRecordChange()

        #expect(sut.presentation == .hidden, "the owner's pass must not stand on the child's card")
        #expect(sut.installed == nil)
        #expect(sut.notice == nil)
        #expect(sut.preparedAdd == nil)
        #expect(sut.removalPrompt == nil)
        #expect(!sut.isWorking)
        // Per pass, not per screen: the owner's bookkeeping is still theirs.
        #expect(ledger.contentChangedAt(serial: "ser-own") == Date(timeIntervalSince1970: 2000))
        #expect(ledger.askedRemoval(serial: "ser-own"))
        #expect(library.removed.isEmpty)

        await sut.refresh()
        #expect(serial(sut) == "ser-kid")
        #expect(transport.statusRecords == [.owner, .guardian])
    }

    @Test(
        "A status read that started for the record that left is dropped",
        arguments: [true, false]
    )
    func staleStatusIsDropped(cleanupRan: Bool) async {
        let sut = makeStore()
        let gate = WalletGate()
        transport.holdStatus(at: gate)
        let stale = Task { @MainActor in await sut.refresh() }
        await wait { transport.statusRecords.count == 1 }

        // The profile changes while the owner's answer is still on its way.
        screen.show(.guardian, id: "kid")
        if cleanupRan { sut.clearOnRecordChange() }
        transport.holdStatus(at: nil)
        await gate.open()
        await stale.value

        #expect(sut.presentation == .hidden, "the owner's answer must not paint the child's card")
        await sut.refresh()
        #expect(serial(sut) == "ser-kid")
    }

    @Test("A replace that started for the record that left never reaches Wallet or the ledger")
    func staleReplaceIsDropped() async {
        library.installedSerials = ["ser-own"]
        ledger.recordInstalled(serial: "ser-own", contentChangedAt: Date(timeIntervalSince1970: 1000))
        let sut = makeStore()
        let gate = WalletGate()
        transport.holdDownload(at: gate)
        let stale = Task { @MainActor in await sut.refresh() }
        await wait { transport.downloadPaths.count == 1 }

        screen.show(.guardian, id: "kid")
        sut.clearOnRecordChange()
        await gate.open()
        await stale.value

        #expect(library.replaced.isEmpty, "bytes downloaded for one record are not installed under another")
        #expect(ledger.contentChangedAt(serial: "ser-own") == Date(timeIntervalSince1970: 1000))
        #expect(sut.presentation == .hidden)
    }

    @Test("Add loads for the record on screen, even while the card still shows another one")
    func addLoadsForTheVisibleRecord() async {
        let sut = makeStore()
        await sut.refresh()
        #expect(serial(sut) == "ser-own")

        // The record changed and nothing told the store yet.
        screen.show(.guardian, id: "kid")
        await sut.addTapped()

        #expect(transport.downloadPaths == [ScopedWalletTransport.kidPath])
        #expect(sut.preparedAdd?.summary.serialNumber == "ser-kid")
        #expect(library.prepared == [Data(ScopedWalletTransport.kidPath.utf8)])
    }

    @Test("An add whose bytes arrive after the record changed opens no sheet")
    func staleAddIsDropped() async {
        let sut = makeStore()
        await sut.refresh()
        let gate = WalletGate()
        transport.holdDownload(at: gate)
        let stale = Task { @MainActor in await sut.addTapped() }
        await wait { transport.downloadPaths.count == 1 }
        #expect(sut.isWorking)

        screen.show(.guardian, id: "kid")
        sut.clearOnRecordChange()
        await gate.open()
        await stale.value

        #expect(sut.preparedAdd == nil)
        #expect(library.prepared.isEmpty)
        #expect(!sut.isWorking)
        #expect(sut.notice == nil)
    }

    @Test("Two managed profiles are two records: the first one's answer does not serve the second")
    func twoManagedProfiles() async {
        screen.show(.guardian, id: "kid-a")
        let sut = makeStore()
        let gate = WalletGate()
        transport.holdStatus(at: gate)
        let stale = Task { @MainActor in await sut.refresh() }
        await wait { transport.statusRecords.count == 1 }

        screen.show(.guardian, id: "kid-b")
        await gate.open()
        await stale.value

        #expect(sut.presentation == .hidden)
    }

    @Test("A version Wallet refused is remembered: not downloaded again until a day passed or a newer one exists")
    func refusedReplaceIsBraked() async {
        library.installedSerials = ["ser-own"]
        library.replaceResult = false
        ledger.recordInstalled(serial: "ser-own", contentChangedAt: Date(timeIntervalSince1970: 1000))
        let sut = makeStore()

        await sut.refresh()
        #expect(transport.downloadPaths.count == 1)
        #expect(library.replaced.count == 1)
        // Wallet said no: the version is not recorded as installed.
        #expect(ledger.contentChangedAt(serial: "ser-own") == Date(timeIntervalSince1970: 1000))

        await sut.refresh()
        await sut.refresh()
        #expect(transport.downloadPaths.count == 1, "the refused version must not be downloaded on every refresh")

        // A day later it is tried once more.
        screen.now += EmergencyWalletStore.refusedReplaceRetryInterval + 1
        await sut.refresh()
        #expect(transport.downloadPaths.count == 2)
        await sut.refresh()
        #expect(transport.downloadPaths.count == 2)

        // A newer version on the server is a new question, at once.
        transport.setOwnChanged(Date(timeIntervalSince1970: 5000))
        await sut.refresh()
        #expect(transport.downloadPaths.count == 3)

        // Once Wallet takes it, the brake is gone with the old version.
        library.replaceResult = true
        screen.now += EmergencyWalletStore.refusedReplaceRetryInterval + 1
        await sut.refresh()
        #expect(ledger.contentChangedAt(serial: "ser-own") == Date(timeIntervalSince1970: 5000))
        await sut.refresh()
        #expect(transport.downloadPaths.count == 4)
    }

    @Test("The ledger keeps one entry per pass: the child's install does not drop the owner's")
    func ledgerKeepsBothPasses() {
        ledger.recordInstalled(serial: "ser-own", contentChangedAt: Date(timeIntervalSince1970: 1))
        ledger.recordAskedRemoval(serial: "ser-own")
        ledger.recordInstalled(serial: "ser-kid", contentChangedAt: Date(timeIntervalSince1970: 2))
        #expect(ledger.contentChangedAt(serial: "ser-own") == Date(timeIntervalSince1970: 1))
        #expect(ledger.askedRemoval(serial: "ser-own"))
        #expect(ledger.contentChangedAt(serial: "ser-kid") == Date(timeIntervalSince1970: 2))
    }

    @Test("The caller's own answers go out without a record selector; the pass routes stay the guardian's")
    func perPersonRoutes() {
        #expect(APIClient.recordRoute(for: EmergencyWalletRepository.relayHintPath, method: .post) == .actor)
        #expect(APIClient.recordRoute(for: EmergencyWalletRepository.readyPushDismissPath, method: .post) == .actor)
        #expect(APIClient.recordRoute(for: EmergencyWalletRepository.statusPath) == .guardianRecord)
        #expect(APIClient.recordRoute(for: EmergencyWalletPass.defaultDownloadPath) == .guardianRecord)
        // Only the two exact paths: nothing under them slips out of the guard.
        #expect(APIClient.recordRoute(for: EmergencyWalletRepository.relayHintPath + "/x", method: .post) == .guardianRecord)
    }
}
