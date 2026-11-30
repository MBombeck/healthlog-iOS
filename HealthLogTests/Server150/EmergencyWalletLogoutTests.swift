import Foundation
@testable import HealthLog
import Testing

// #193 (server 1.50.0) — sign-out and the emergency card in Apple Wallet:
// the ledger in UserDefaults and the card's state belong to the leaving
// account; the pass in Wallet is Apple's library and stays.

@Suite("Emergency wallet sign-out (#193)")
@MainActor
struct EmergencyWalletLogoutTests {
    @Test("Update path: sign-out drops the ledger and the card; the pass in Wallet stays")
    func logoutClearsLedger() async throws {
        let defaults = try #require(UserDefaults(suiteName: "wallet-logout-\(UUID().uuidString)"))
        let ledger = EmergencyWalletLedger(defaults: defaults)
        let library = FakeWalletLibrary()
        library.installedSerials = ["ser-1"]
        // An installation that already holds a ledger from the leaving account.
        ledger.recordInstalled(serial: "ser-1", contentChangedAt: Date(timeIntervalSince1970: 1000))
        ledger.recordAskedRemoval(serial: "ser-1")
        ledger.setRetryNotBefore(Date(timeIntervalSince1970: 99999))
        let sut = EmergencyWalletStore(
            transport: FakeWalletTransport(status: .success(walletApple(pass: walletPass()))),
            library: library,
            ledger: ledger,
            featureOpen: { true },
            stateOpen: { false },
            record: { .owner },
            origin: { walletOrigin },
            now: { Date(timeIntervalSince1970: 10000) },
            sleep: { _ in }
        )
        await sut.refresh()

        sut.clearOnLogout()

        #expect(sut.presentation == .hidden)
        #expect(sut.installed == nil)
        #expect(sut.removalPrompt == nil)
        #expect(sut.relayDialog == nil)
        #expect(ledger.contentChangedAt(serial: "ser-1") == nil)
        #expect(!ledger.askedRemoval(serial: "ser-1"))
        #expect(ledger.retryNotBefore == nil)
        #expect(defaults.object(forKey: EmergencyWalletLedger.defaultsKey) == nil)
        #expect(library.removed.isEmpty, "Apple's library is not touched")
    }
}
