import Foundation
@testable import HealthLog
import Testing

// #193 (server 1.50.0) — the relay gate of the emergency card in Apple
// Wallet: `state`, `relayAction`, `relayHintDismissed` and the relay-hint POST
// behind `profile.emergency-card-apple-wallet-state`.

private func gated(
    _ state: EmergencyWalletApple.State?,
    action: EmergencyWalletApple.RelayAction? = nil,
    dismissed: Bool = false,
    available: Bool = false,
    reason: EmergencyWalletApple.Reason = .relayNotReady,
    pass: EmergencyWalletPass? = nil
) -> EmergencyWalletApple {
    EmergencyWalletApple(
        available: available,
        reason: reason,
        passTypeIdentifier: "pass.dev.healthlog.emergency",
        pass: pass,
        state: state,
        relayAction: action,
        relayHintDismissed: dismissed
    )
}

@Suite("Emergency wallet relay gate (#193)")
struct EmergencyWalletRelayGateTests {
    private let web = URL(string: "https://health.example.org/emergency-card#wallet") ?? URL(filePath: "/")

    private func shown(_ apple: EmergencyWalletApple, stateOpen: Bool = true) -> EmergencyWalletPolicy.Presentation {
        EmergencyWalletPolicy.presentation(apple: apple, featureOpen: true, stateOpen: stateOpen, origin: walletOrigin)
    }

    @Test("state, relayAction and relayHintDismissed decode; unknown words land on unknown; absent is nil")
    func decoding() throws {
        let json = WalletJSON.apple(available: false, reason: "relay_not_ready")
            .replacingOccurrences(
                of: #""pass":null"#,
                with: #""pass":null,"state":"relay_off","relayAction":"ask_admin","relayHintDismissed":true"#
            )
        let decoded = try WalletJSON.decode(EmergencyWalletApple.self, json)
        #expect(decoded.state == .relayOff)
        #expect(decoded.relayAction == .askAdmin)
        #expect(decoded.relayHintDismissed)
        let future = WalletJSON.apple()
            .replacingOccurrences(of: #""pass":null"#, with: #""pass":null,"state":"moon","relayAction":"sing""#)
        let unknown = try WalletJSON.decode(EmergencyWalletApple.self, future)
        #expect(unknown.state == .unknown)
        #expect(unknown.relayAction == .unknown)
        let older = try WalletJSON.decode(EmergencyWalletApple.self, WalletJSON.apple())
        #expect(older.state == nil)
        #expect(older.relayAction == nil)
        #expect(older.relayHintDismissed == false)
    }

    @Test("Every state without a pass")
    func eachStateWithoutPass() {
        #expect(shown(gated(.available, available: true, reason: .ok)) == .createOnWeb(web))
        #expect(shown(gated(.relayOff, action: .enable)) == .createOnWeb(web, gate: .relayOff(.enable, hintDismissed: false)))
        #expect(shown(gated(.relayOff, action: .askAdmin, dismissed: true))
            == .createOnWeb(web, gate: .relayOff(.askAdmin, hintDismissed: true)))
        #expect(shown(gated(.relayNotReady)) == .createOnWeb(web, gate: .relayNotReady, note: .relayNotReady))
        for state: EmergencyWalletApple.State in [.notConfigured, .noHttpsOrigin, .apiDisabled, .notAllowed, .unknown] {
            #expect(shown(gated(state, reason: .signerOff)) == .hidden)
        }
    }

    @Test("A missing relayAction with relay_off reads as unknown (the one-button dialog)")
    func missingAction() {
        #expect(shown(gated(.relayOff)) == .createOnWeb(web, gate: .relayOff(.unknown, hintDismissed: false)))
    }

    @Test("With a pass: relay_off gates the add, relay_not_ready disables it with the reason, others keep the reason note")
    func withPass() {
        let live = walletPass()
        let id = "pass.dev.healthlog.emergency"
        #expect(shown(gated(.relayOff, action: .enable, pass: live))
            == .pass(live, passTypeIdentifier: id, note: nil, gate: .relayOff(.enable, hintDismissed: false)))
        #expect(shown(gated(.relayNotReady, pass: live)) == .pass(live, passTypeIdentifier: id, note: .relayNotReady, gate: .relayNotReady))
        #expect(shown(gated(.apiDisabled, reason: .apiDisabled, pass: live))
            == .pass(live, passTypeIdentifier: id, note: .apiDisabled, gate: .open))
        #expect(shown(gated(.available, available: true, reason: .ok, pass: live)) == .pass(live, passTypeIdentifier: id, note: nil))
    }

    @Test("Without the state key the card renders from available, as before")
    func withoutStateKey() {
        #expect(shown(gated(.relayOff, action: .enable), stateOpen: false) == .hidden)
        #expect(shown(gated(.relayOff, action: .enable, available: true, reason: .ok), stateOpen: false) == .createOnWeb(web))
    }

    @Test("The state key is a known key")
    func knownKey() {
        #expect(ServerFeatureKeys.joined(["profile.emergency-card-apple-wallet-state"]) == "profile.emergency-card-apple-wallet-state")
    }

    @Test("The relay-hint POST goes to its route with dismissed true")
    func dismissPost() async throws {
        let api = ScriptedDocumentsAPI()
        let paths = WalletPathLog()
        api.route = { method, path, _ in
            paths.append("\(method.rawValue) \(path)")
            return EmptyResponse()
        }
        try await EmergencyWalletRepository(api: api).dismissRelayHint()
        #expect(paths.all == ["POST /api/emergency-card/wallet/apple/relay-hint"])
        // The answer is kept per person, not per record: no selector, so a
        // delegate's selected record does not refuse it on the device.
        #expect(APIClient.recordRoute(for: "/api/emergency-card/wallet/apple/relay-hint", method: .post) == .actor)
    }
}

extension EmergencyWalletStoreTests {
    @Test("relay_off, enable: a tap opens the admin dialog; Not now records the no once")
    func relayEnableDeclined() async {
        let transport = FakeWalletTransport(status: .success(gated(.relayOff, action: .enable)))
        let sut = store(transport, stateOpen: true)
        await sut.refresh()
        sut.gatedActionTapped()
        #expect(sut.relayDialog?.offersTurnOn == true)
        #expect(sut.relayDialog?.webURL?.absoluteString == "https://health.example.org/emergency-card#wallet")
        await sut.relayDialogDeclined()
        #expect(transport.dismissCalls == 1)
        #expect(sut.relayDialog == nil)
        #expect(sut.gate == .relayOff(.enable, hintDismissed: true))
        // The action stays and still explains; a second no sends nothing.
        sut.gatedActionTapped()
        #expect(sut.relayDialog != nil)
        await sut.relayDialogDeclined()
        #expect(transport.dismissCalls == 1)
    }

    @Test("relay_off, enable: Turn on opens the web card and records nothing")
    func relayEnableTurnOn() async {
        let transport = FakeWalletTransport(status: .success(gated(.relayOff, action: .enable)))
        let sut = store(transport, stateOpen: true)
        await sut.refresh()
        sut.gatedActionTapped()
        #expect(sut.relayDialogTurnOn()?.absoluteString == "https://health.example.org/emergency-card#wallet")
        #expect(sut.relayDialog == nil)
        #expect(transport.dismissCalls == 0)
    }

    @Test("relay_off, ask_admin and unknown: the one-button dialog; Close records the no")
    func relayAskAdmin() async {
        for action: EmergencyWalletApple.RelayAction in [.askAdmin, .unknown] {
            let transport = FakeWalletTransport(status: .success(gated(.relayOff, action: action)))
            let sut = store(transport, stateOpen: true)
            await sut.refresh()
            sut.gatedActionTapped()
            #expect(sut.relayDialog?.offersTurnOn == false)
            await sut.relayDialogDeclined()
            #expect(transport.dismissCalls == 1)
        }
    }

    @Test("relayHintDismissed: nothing opens unasked, the tap still explains, no second POST")
    func hintAlreadyDismissed() async {
        let transport = FakeWalletTransport(status: .success(gated(.relayOff, action: .askAdmin, dismissed: true)))
        let sut = store(transport, stateOpen: true)
        await sut.refresh()
        #expect(sut.relayDialog == nil)
        sut.gatedActionTapped()
        #expect(sut.relayDialog != nil)
        await sut.relayDialogDeclined()
        #expect(transport.dismissCalls == 0)
    }

    @Test("A failed relay-hint POST keeps the hint")
    func dismissFails() async {
        let transport = FakeWalletTransport(status: .success(gated(.relayOff, action: .askAdmin)))
        transport.setDismissResult(.failure(HLError.offline))
        let sut = store(transport, stateOpen: true)
        await sut.refresh()
        sut.gatedActionTapped()
        await sut.relayDialogDeclined()
        #expect(sut.gate == .relayOff(.askAdmin, hintDismissed: false))
    }

    @Test("relay_off with a pass: the add tap opens the dialog and downloads nothing")
    func relayOffAdd() async {
        let transport = FakeWalletTransport(
            status: .success(gated(.relayOff, action: .enable, pass: walletPass())),
            downloads: [.success(.pass(Data([1]), state: .live))]
        )
        let sut = store(transport, stateOpen: true)
        await sut.refresh()
        await sut.addTapped()
        #expect(transport.downloadCalls == 0)
        #expect(sut.relayDialog != nil)
    }

    @Test("relay_not_ready: the add does nothing, the status is read again once after a wait")
    func relayNotReady() async {
        let transport = FakeWalletTransport(
            status: .success(gated(.relayNotReady, pass: walletPass())),
            downloads: [.success(.pass(Data([1]), state: .live))]
        )
        let sut = store(transport, stateOpen: true)
        await sut.refresh()
        await sut.addTapped()
        #expect(transport.downloadCalls == 0)
        #expect(sut.relayDialog == nil)
        sut.gatedActionTapped()
        #expect(sut.relayDialog == nil)
        for _ in 0 ..< 50 where transport.statusCalls < 2 {
            await Task.yield()
        }
        #expect(sleeps.waits == [60])
        #expect(transport.statusCalls == 2)
    }

    @Test("Without the state key a relay_off block changes nothing")
    func stateKeyClosed() async {
        let transport = FakeWalletTransport(status: .success(gated(.relayOff, action: .enable, available: true, reason: .ok)))
        let sut = store(transport, stateOpen: false)
        await sut.refresh()
        #expect(sut.gate == .open)
        sut.gatedActionTapped()
        #expect(sut.relayDialog == nil)
        #expect(transport.dismissCalls == 0)
    }
}
