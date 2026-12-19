import CryptoKit
import Foundation
@testable import HealthLog
import Testing

/// Server finding 27.11.: a new iPhone set up from the old one carried "relay
/// on" in its restored `UserDefaults`, held no key and no sign-in, and the
/// server had neither consent nor binding for its new device id. #223:
/// the restored "on" is the person's own choice, so the new device binds with
/// a key of its own without asking; only a changed consent text asks again.
extension PushRelayStoreTests {
    /// The same `UserDefaults` (a backup carries them), another Keychain
    /// (it carries no `ThisDeviceOnly` item).
    func storeOnAnotherDevice(_ keychain: KeychainStoring, reRegisterCount: Counter = Counter()) -> PushRelayStore {
        let box = clockBox
        let store = PushRelayStore(
            api: nil,
            keyring: RelayKeyring(store: keychain),
            client: RelayClient(transport: transport, pinnedKeys: [transport.relayKey.publicKey], clock: { box.now }),
            defaults: defaults,
            appGroupDefaults: group,
            ledger: ledger,
            replayStore: RelayMemoryReplayStore(),
            accountKey: { "acct" },
            clock: { box.now }
        )
        store.liveActivityFeature = { true }
        store.reRegister = { reRegisterCount.value += 1 }
        return store
    }

    /// The old device: relay on and bound, Live Activity updates consented,
    /// a push-to-start token on disk.
    func oldDeviceWithEverythingOn() async -> PushRelayStore {
        let old = makeStore()
        old.liveActivityFeature = { true }
        await old.apply(offered())
        await old.turnOn(liveActivityUpdates: true)
        _ = fields(old)
        await old.apply(liveActivityOffered())
        await old.notePushToStartToken(String(repeating: "ab", count: 32))
        _ = fields(old)
        return old
    }

    /// What the server says about a device it holds nothing for.
    func offeredWithLiveActivity(
        consent: Bool = false,
        relayState: RelayCapability.DeviceRelayState = .none,
        envelope: Int? = nil
    ) -> RelayCapability {
        var capability = offered(consent: consent, relayState: relayState, envelope: envelope)
        capability.liveActivity = ["end", "start", "update"]
        capability.liveActivityConsentTextVersion = "2026-11-21"
        return capability
    }

    // MARK: A new device from a backup (#223: bound again, not asked)

    @Test("backup on a new device: local on, server none: bound again with this device's own key, without asking")
    func backupOnNewDeviceBindsAgain() async throws {
        let old = await oldDeviceWithEverythingOn()
        #expect(old.isOn)
        #expect(old.liveActivityUpdatesOn)
        let oldKey = try #require(keyring.bindingKey()).publicKey.rawRepresentation

        let posts = Counter()
        let newKeychain = InMemoryKeychain()
        let restored = storeOnAnotherDevice(newKeychain, reRegisterCount: posts)
        #expect(restored.isOn, "the backup carried the flag")
        await restored.apply(offeredWithLiveActivity())

        #expect(restored.isOn)
        #expect(restored.liveActivityUpdatesOn)
        #expect(!restored.needsReconnect)
        #expect(!restored.asksRelayQuestion, "the person is not asked again")
        #expect(!restored.notOnThisDevice)
        #expect(posts.value == 1, "the binding goes at once")
        #expect(restored.pushToStartToken == nil, "the other device's push-to-start token is not kept")

        let body = fields(restored)
        #expect(body.relayConsent?.granted == true)
        let binding = try #require(body.relayBinding)
        #expect(binding.statement.seq == 1)
        #expect(Data(relayBase64URL: binding.bindingKey) != oldKey, "a key made on this device")
        #expect(RelayKeyring(store: newKeychain).bindingKey() != nil)
        // The old device is untouched: its key and its Keychain are its own.
        #expect(keyring.bindingKey()?.publicKey.rawRepresentation == oldKey)

        // The server bound it: nothing more goes, also after a relaunch.
        await restored.apply(offeredWithLiveActivity(consent: true, relayState: .bound, envelope: 1))
        #expect(restored.isOn)
        #expect(restored.registrationFields(apnsTokenHex: apnsToken.relayHex).relayBinding == nil)
        let relaunched = storeOnAnotherDevice(newKeychain)
        await relaunched.apply(offeredWithLiveActivity(consent: true, relayState: .bound, envelope: 1))
        #expect(relaunched.isOn)
        #expect(relaunched.registrationFields(apnsTokenHex: apnsToken.relayHex).relayBinding == nil)
    }

    @Test("backup on a new device, server does not know the device yet: bound again the same way")
    func backupOnNewDeviceWithoutDeviceBlock() async throws {
        _ = await oldDeviceWithEverythingOn()
        let posts = Counter()
        let restored = storeOnAnotherDevice(InMemoryKeychain(), reRegisterCount: posts)
        var capability = offeredWithLiveActivity()
        capability.device = nil
        await restored.apply(capability)
        #expect(restored.isOn)
        #expect(!restored.asksRelayQuestion)
        let body = fields(restored)
        #expect(body.relayConsent?.granted == true)
        #expect(try #require(body.relayBinding).statement.seq == 1)
    }

    @Test("backup on a new device that an earlier build ran on: the consent the server holds without a binding gets one")
    func consentWithoutBindingIsBound() async throws {
        _ = await oldDeviceWithEverythingOn()
        let posts = Counter()
        let restored = storeOnAnotherDevice(InMemoryKeychain(), reRegisterCount: posts)
        // Build 333 on the new device: `relayConsent.granted: true` went with
        // every registration, a binding never did.
        await restored.apply(offeredWithLiveActivity(consent: true, relayState: .none))
        #expect(restored.isOn)
        #expect(posts.value == 1)
        // The same reading again before the registration landed: no second
        // binding (the post it may cause carries the push key the server lacks).
        await restored.apply(offeredWithLiveActivity(consent: true, relayState: .none))
        let body = fields(restored)
        #expect(body.relayConsent?.granted == true, "nothing is withdrawn")
        #expect(try #require(body.relayBinding).statement.seq == 1)
        #expect(restored.registrationFields(apnsTokenHex: apnsToken.relayHex).relayBinding == nil, "once")
    }

    @Test("backup on a new device under a consent text that changed since: asked again with the sentence, nothing sent")
    func backupUnderChangedTextAsks() async {
        _ = await oldDeviceWithEverythingOn()
        let newKeychain = InMemoryKeychain()
        let restored = storeOnAnotherDevice(newKeychain)
        var changed = offeredWithLiveActivity()
        changed.consentTextVersion = "2026-12-b"
        await restored.apply(changed)
        #expect(!restored.isOn)
        #expect(restored.asksRelayQuestion)
        #expect(restored.notOnThisDevice)
        #expect(restored.registrationFields(apnsTokenHex: apnsToken.relayHex).relayConsent == nil)
        #expect(RelayKeyring(store: newKeychain).bindingKey() == nil)
        // "Not now" there answers there; the sentence goes.
        restored.answerNotNow()
        let relaunched = storeOnAnotherDevice(newKeychain)
        await relaunched.apply(changed)
        #expect(!relaunched.asksRelayQuestion)
        #expect(!relaunched.isOn)
        #expect(!relaunched.notOnThisDevice)
    }

    // MARK: The cases that must not change

    @Test("a fresh device without a backup: asked as before, without the sentence")
    func freshDeviceWithoutBackup() async {
        let posts = Counter()
        let store = makeStore(reRegisterCount: posts)
        await store.apply(offered())
        #expect(store.asksRelayQuestion)
        #expect(!store.notOnThisDevice)
        #expect(!store.isOn)
        #expect(store.registrationFields(apnsTokenHex: apnsToken.relayHex).relayConsent == nil)
    }

    @Test("the same device after a reinstall: defaults and keys gone, asked as before; a consent the row kept is withdrawn once")
    func sameDeviceAfterReinstall() async {
        let before = await oldDeviceWithEverythingOn()
        #expect(before.isOn)
        // iOS removed the defaults with the app; the fresh-install guard
        // wiped the push keys the Keychain kept.
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("hl.") {
            defaults.removeObject(forKey: key)
        }
        keyring.wipe(keepingRevocations: false)

        let posts = Counter()
        let reinstalled = makeStore(reRegisterCount: posts)
        await reinstalled.apply(offered())
        #expect(reinstalled.asksRelayQuestion)
        #expect(!reinstalled.notOnThisDevice)
        #expect(reinstalled.registrationFields(apnsTokenHex: apnsToken.relayHex).relayConsent == nil)
        #expect(posts.value <= 1, "only the push key")

        // The server kept the consent of the row (same device id).
        let kept = Counter()
        let second = makeStore(reRegisterCount: kept)
        await second.apply(offered(consent: true, relayState: .none, envelope: 1))
        #expect(!second.isOn)
        #expect(kept.value == 1)
        #expect(fields(second).relayConsent?.granted == false)
        await second.apply(offered(consent: true, relayState: .none, envelope: 1))
        #expect(kept.value == 1, "a server that keeps saying so is not answered on every reading")
    }

    @Test("the same device without a change stays on: relaunch, bound")
    func sameDeviceStaysOn() async {
        _ = await oldDeviceWithEverythingOn()
        let posts = Counter()
        let relaunched = makeStore(reRegisterCount: posts)
        relaunched.liveActivityFeature = { true }
        var bound = liveActivityOffered()
        bound.device?.liveActivityConsent = true
        await relaunched.apply(bound)
        #expect(relaunched.isOn)
        #expect(relaunched.liveActivityUpdatesOn)
        #expect(!relaunched.notOnThisDevice)
        #expect(!relaunched.asksRelayQuestion)
        #expect(relaunched.registrationFields(apnsTokenHex: apnsToken.relayHex).relayConsent?.granted == true)
    }

    @Test("the same device whose binding the server lost stays on and binds again by itself (#223)")
    func sameDeviceServerLostBinding() async throws {
        _ = await oldDeviceWithEverythingOn()
        // Days later the server lost the binding.
        clockBox.now = clockBox.now.addingTimeInterval(3 * 24 * 60 * 60)
        let posts = Counter()
        let relaunched = makeStore(reRegisterCount: posts)
        relaunched.liveActivityFeature = { true }
        await relaunched.apply(offeredWithLiveActivity(consent: false, relayState: .none))
        #expect(relaunched.isOn, "the key is here: the consent was given on this device")
        #expect(!relaunched.needsReconnect)
        #expect(!relaunched.notOnThisDevice)
        #expect(posts.value == 1)
        let body = fields(relaunched)
        #expect(body.relayConsent?.granted == true)
        #expect(try #require(body.relayBinding).statement.seq == 2, "the same key, the next seq")
    }

    @Test("update path: turned on by an earlier build that never got to sign a binding, relaunched: bound now")
    func turnedOnWithoutEverBinding() async throws {
        // What `turnOn()` of 1.7.0 (333) left when no registration followed:
        // the flags, and a Keychain item without a binding key.
        defaults.set(true, forKey: "hl.pushRelay.acct.on")
        defaults.set(true, forKey: "hl.pushRelay.acct.answered")
        defaults.set("2026-11-a", forKey: "hl.pushRelay.acct.consentVersion")
        let store = makeStore()
        await store.apply(offered())
        #expect(store.isOn)
        #expect(!store.asksRelayQuestion)
        let body = store.registrationFields(apnsTokenHex: apnsToken.relayHex)
        #expect(body.relayConsent?.granted == true)
        #expect(try #require(body.relayBinding).statement.seq == 1)
    }

    @Test("Turn on makes the binding key at once, so a relaunch before the first registration stays on")
    func turnOnWithoutRegistrationSurvivesRelaunch() async {
        let store = makeStore()
        await store.apply(offered())
        await store.turnOn()
        #expect(keyring.bindingKey() != nil)
        let relaunched = makeStore()
        await relaunched.apply(offered())
        #expect(relaunched.isOn)
        #expect(!relaunched.notOnThisDevice)
    }

    // MARK: Turned on before the first APNs token (iPad, build 334)

    /// A fresh install whose notification permission the question asks for:
    /// "Turn on" runs before iOS delivered a token, so the re-post sends
    /// nothing, and the `/me` reading after it finds no binding.
    func freshIPadWithoutToken(reRegisterCount: Counter = Counter()) -> PushRelayStore {
        let store = makeStore(reRegisterCount: reRegisterCount)
        // No Live Activities on the iPad: the server's gate stays shut.
        store.liveActivityFeature = { false }
        return store
    }

    @Test("iPad, fresh install: Turn on in the question before the first token, then /me and the registration: on, consent and binding go")
    func turnOnBeforeFirstTokenStaysOn() async throws {
        let posts = Counter()
        let store = freshIPadWithoutToken(reRegisterCount: posts)
        // The question on the dashboard.
        var unknownDevice = offered()
        unknownDevice.device = nil
        await store.apply(unknownDevice)
        #expect(store.asksRelayQuestion)

        // "Turn on": the re-post finds no token and sends nothing.
        let before = posts.value
        await store.turnOn(liveActivityUpdates: true)
        #expect(posts.value == before + 1)
        #expect(store.isOn)

        // The `/me` after it: the server knows no device yet, then one
        // without binding.
        await store.apply(unknownDevice)
        await store.apply(offered(consent: false, relayState: .none))
        #expect(store.isOn, "nothing was sent yet: not blocked")
        #expect(store.unavailable == nil)
        #expect(!store.needsReconnect)
        #expect(!store.notOnThisDevice)
        #expect(!store.asksRelayQuestion)
        #expect(defaults.bool(forKey: "hl.pushRelay.acct.on"))

        // The token arrives: the registration carries consent and binding.
        let body = fields(store)
        #expect(body.relayConsent?.granted == true)
        let binding = try #require(body.relayBinding)
        #expect(binding.statement.seq == 1)

        // The server bound it.
        await store.apply(offered(consent: true, relayState: .bound, envelope: 1))
        #expect(store.isOn)
        #expect(store.showsSettings)
        #expect(store.unavailable == nil)
        #expect(!store.needsReconnect)
        #expect(store.registrationFields(apnsTokenHex: apnsToken.relayHex).relayBinding == nil, "bound once")
    }

    @Test("iPad: the app ends before the first token; after the relaunch the binding still goes and the relay stays on")
    func turnOnBeforeFirstTokenSurvivesRelaunch() async throws {
        let store = freshIPadWithoutToken()
        await store.apply(offered())
        await store.turnOn(liveActivityUpdates: true)

        let relaunched = freshIPadWithoutToken()
        await relaunched.apply(offered(consent: false, relayState: .none))
        #expect(relaunched.isOn)
        #expect(!relaunched.notOnThisDevice)
        #expect(!relaunched.needsReconnect, "the person tapped Turn on; nothing to reconnect")
        let body = fields(relaunched)
        #expect(body.relayConsent?.granted == true)
        #expect(try #require(body.relayBinding).statement.seq == 1)
        await relaunched.apply(offered(consent: true, relayState: .bound, envelope: 1))
        #expect(relaunched.isOn)
        #expect(!relaunched.needsReconnect)
    }

    @Test("a binding that reached the server and is not held still reads as blocked (§4)")
    func sentBindingWithoutAnswerStaysBlocked() async {
        let store = freshIPadWithoutToken()
        await store.apply(offered())
        await store.turnOn()
        await store.apply(offered(consent: false, relayState: .none))
        #expect(store.isOn)
        _ = fields(store)
        await store.apply(offered(consent: true, relayState: .none, envelope: 1))
        #expect(store.unavailable == .blocked)
        #expect(!store.isOn)
    }

    @Test("on without a readable binding key, but the server holds this device's binding: on stays, nothing is withdrawn")
    func serverBindingProvesThisDevice() async {
        _ = await oldDeviceWithEverythingOn()
        let posts = Counter()
        let store = storeOnAnotherDevice(InMemoryKeychain(), reRegisterCount: posts)
        await store.apply(offeredWithLiveActivity(consent: true, relayState: .bound, envelope: 1))
        #expect(store.isOn)
        #expect(!store.notOnThisDevice)
        #expect(!store.asksRelayQuestion)
        #expect(posts.value <= 1, "only the new push key")
        #expect(store.registrationFields(apnsTokenHex: apnsToken.relayHex).relayConsent?.granted == true)
    }

    /// `/api/auth/me` as the server writes it, for this device's state.
    func meAnswer(consent: Bool, relayState: String) throws -> AuthMeRelay {
        let json: [String: Any] = [
            "id": "usr_marc",
            "push": [
                "relay": [
                    "available": true, "offered": true, "state": "ok", "instanceId": instanceId,
                    "senderKeys": [["publicKey": sender.publicKey.rawRepresentation.relayBase64URL, "status": "current"]],
                    "envelopeVersions": [1], "liveActivity": ["end"],
                    "privacyUrl": "https://push.healthlog.dev/privacy", "consentTextVersion": "2026-11-a"
                ],
                "device": [
                    "transport": consent ? "relay" : "none", "envelope": 1, "consent": consent, "relayState": relayState
                ]
            ]
        ]
        return try JSONDecoder().decode(AuthMeRelay.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test("iPad, build 334: the foreground's /me still on its way while Turn on binds; its late answer does not turn the relay off")
    func lateForegroundReadingAfterTurnOn() async throws {
        let stale = try meAnswer(consent: false, relayState: "none")
        let bound = try meAnswer(consent: true, relayState: "bound")
        let gate = MeGate()
        let api = ScriptedDocumentsAPI()
        api.route = { _, path, _ in
            guard path == "/api/auth/me" else { throw HLError.unknown(path) }
            // The first reading is the foreground's, answered only after the tap.
            return await gate.answer(first: stale, later: bound)
        }
        let box = clockBox
        let store = PushRelayStore(
            api: api,
            keyring: keyring,
            client: RelayClient(transport: transport, pinnedKeys: [transport.relayKey.publicKey], clock: { box.now }),
            defaults: defaults,
            appGroupDefaults: group,
            ledger: ledger,
            replayStore: RelayMemoryReplayStore(),
            accountKey: { "acct" },
            clock: { box.now }
        )
        let token = apnsToken.relayHex
        var sent: [DeviceRegistrationPushFields] = []
        // A token is cached: every re-post reaches the server and is taken.
        store.reRegister = { [weak store] in
            guard let store else { return }
            let body = store.registrationFields(apnsTokenHex: token)
            sent.append(body)
            store.registrationAccepted(body)
        }
        await store.apply(offered())
        #expect(store.asksRelayQuestion)

        // The app comes to the foreground: `/me` goes out and waits.
        let foreground = Task { await store.refresh() }
        while await gate.calls == 0 {
            await Task.yield()
        }
        // The tap on "Turn on" in the dashboard card.
        await store.turnOn(liveActivityUpdates: true)
        #expect(store.isOn)
        // The foreground's answer arrives now, written before the binding.
        await gate.release()
        await foreground.value

        #expect(store.isOn, "a reading from before the tap says nothing about the binding")
        #expect(store.unavailable == nil)
        #expect(!store.needsReconnect)
        #expect(!store.notOnThisDevice)
        #expect(store.capability.device?.relayState == .bound)
        #expect(defaults.bool(forKey: "hl.pushRelay.acct.on"))
        #expect(sent.contains { $0.relayConsent?.granted == true && $0.relayBinding != nil })
        #expect(!sent.contains { $0.relayConsent?.granted == false }, "no withdrawal went out")
        await store.refresh()
        #expect(store.isOn)
    }

    // MARK: Two devices, one dose

    @Test("a dose taken on the other device, confirmed by a sealed silent push, runs the intake reconcile")
    func sealedSilentConfirmationReconciles() async throws {
        let store = makeStore()
        await store.apply(sealing(envelope: 1))
        _ = fields(store)
        let iat = Int(now.timeIntervalSince1970)
        let json: [String: Any] = [
            "v": 1, "t": RelayTemplate.intakeRecorded, "id": RelayTestSealer.ulid(41), "iat": iat, "exp": iat + 3600,
            "d": ["medicationId": "med-1", "scheduledAt": "2026-11-27T19:00:00.000Z"]
        ]
        let recipient = try #require(keyring.recipientKeys().first).publicKey
        let envelope = try RelayTestSealer.seal(json, to: recipient, from: sender, apnsToken: apnsToken, pushClass: .silent)
        let decision = await store.silentDecision(userInfo: ["aps": ["content-available": 1], "e": envelope.relayBase64URL])
        #expect(decision == .opened(RelayTemplate.intakeSync), "the reconcile that ends the Activity of that dose")
    }

    @Test("a Keychain that cannot answer decides nothing: on stays on")
    func lockedKeychainDecidesNothing() async {
        _ = await oldDeviceWithEverythingOn()
        let locked = storeOnAnotherDevice(LockedKeychain())
        #expect(locked.holdsBindingKey == nil)
        await locked.apply(offeredWithLiveActivity())
        #expect(locked.isOn)
        #expect(!locked.notOnThisDevice)
        #expect(defaults.bool(forKey: "hl.pushRelay.acct.on"))
    }
}

/// Holds the first `/me` until the test releases it; every later one answers
/// at once.
private actor MeGate {
    private(set) var calls = 0
    private var waiting: CheckedContinuation<Void, Never>?
    private var released = false

    func answer(first: AuthMeRelay, later: AuthMeRelay) async -> AuthMeRelay {
        calls += 1
        guard calls == 1 else { return later }
        if !released {
            await withCheckedContinuation { waiting = $0 }
        }
        return first
    }

    func release() {
        released = true
        waiting?.resume()
        waiting = nil
    }
}

/// A Keychain before the first unlock: it answers nothing and takes nothing.
private struct LockedKeychain: KeychainStoring {
    func setString(_: String, forKey _: String) throws {
        throw KeychainError.encoding
    }

    func getString(forKey _: String) -> String? {
        nil
    }

    func setData(_: Data, forKey _: String) throws {
        throw KeychainError.encoding
    }

    func getData(forKey _: String) -> Data? {
        nil
    }

    func remove(forKey _: String) throws {}

    func removeAll() throws {}

    func readData(forKey _: String) -> KeychainRead {
        .unavailable(errSecInteractionNotAllowed)
    }
}
