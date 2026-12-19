import Foundation
@testable import HealthLog
import Testing

/// #223: a relay the person wants and the server lost is bound again
/// without asking, at most once per trigger and under the rebind policy. A
/// relay the person turned off stays off.
extension PushRelayStoreTests {
    /// A store that reads `/me` from `api` and whose re-posts reach the
    /// server and are taken, recording each body.
    func healingStore(api: ScriptedDocumentsAPI, sent: HealSentBodies) -> PushRelayStore {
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
        store.scheduleRebindCheck = { _ in }
        let token = apnsToken.relayHex
        store.reRegister = { [weak store] in
            guard let store else { return }
            let body = store.registrationFields(apnsTokenHex: token)
            sent.bodies.append(body)
            store.registrationAccepted(body)
        }
        return store
    }

    /// The relay on and bound on this device, some days ago.
    func boundDaysAgo() async -> PushRelayStore {
        let store = makeStore()
        await store.apply(offered())
        await store.turnOn()
        _ = fields(store)
        await store.apply(offered(consent: true, relayState: .bound, envelope: 1))
        clockBox.now = clockBox.now.addingTimeInterval(3 * 24 * 60 * 60)
        return store
    }

    // MARK: Update path

    @Test("update path: switch on, the registration answer says consent false: the opt-in goes again, exactly once")
    func registrationAnswerWithoutConsentBindsOnce() async throws {
        _ = await boundDaysAgo()
        let posts = Counter()
        let store = makeStore(reRegisterCount: posts)
        store.scheduleRebindCheck = { _ in }
        await store.apply(offered(consent: true, relayState: .bound, envelope: 1))
        #expect(posts.value == 0)

        // The server lost consent and binding (a removed row, a reset relay).
        let lost = RelayCapability.Device(transport: .none, envelope: 1, consent: false, relayState: .none, reportsRelayState: true)
        store.noteRegistrationAnswer(lost)
        store.noteRegistrationAnswer(lost)
        await Task.yield()
        await Task.yield()
        #expect(posts.value == 1, "one post, however often the answer says so")
        let body = fields(store)
        #expect(body.relayConsent?.granted == true)
        #expect(try #require(body.relayBinding).statement.seq == 2)
        // The answer to that body names its own binding's state: no second one.
        store.noteRegistrationAnswer(lost)
        await Task.yield()
        #expect(posts.value == 1)
        #expect(store.registrationFields(apnsTokenHex: apnsToken.relayHex).relayBinding == nil)
    }

    @Test("an answer that does not name relayState binds nothing")
    func answerWithoutRelayStateBindsNothing() async {
        _ = await boundDaysAgo()
        let posts = Counter()
        let store = makeStore(reRegisterCount: posts)
        await store.apply(offered(consent: true, relayState: .bound, envelope: 1))
        store.noteRegistrationAnswer(RelayCapability.Device(transport: .relay, envelope: 1))
        await Task.yield()
        #expect(posts.value == 0)
        #expect(store.registrationFields(apnsTokenHex: apnsToken.relayHex).relayBinding == nil)
    }

    // MARK: Sign-out and sign-in again

    @Test("on before a sign-out: the next sign-in of the account turns it on again, without asking, once")
    func signInAgainResumes() async throws {
        let posts = Counter()
        let store = makeStore(reRegisterCount: posts)
        store.liveActivityFeature = { true }
        await store.apply(offered())
        await store.turnOn(liveActivityUpdates: true)
        _ = fields(store)
        await store.apply(liveActivityOffered())
        _ = fields(store)
        #expect(store.liveActivityUpdatesOn)
        // The device row was removed on the web: the session ends.
        await store.handleSignOut()
        #expect(!store.isOn)
        let before = posts.value

        // Signed in again; the server holds nothing for this device.
        var fresh = liveActivityOffered()
        fresh.device = .init(transport: .none, envelope: 1, consent: false, relayState: .none)
        await store.apply(fresh)
        #expect(store.isOn)
        #expect(store.liveActivityUpdatesOn, "the Live Activity consent comes back with it")
        #expect(!store.asksRelayQuestion)
        #expect(posts.value > before)
        let body = fields(store)
        #expect(body.relayConsent?.granted == true)
        #expect(try #require(body.relayBinding).statement.seq == 1, "a new key after the sign-out wiped the keys")
        #expect(body.liveActivityConsent != nil)

        // Bound; then the person turns it off and signs out: nothing comes back.
        await store.apply(offered(consent: true, relayState: .bound, envelope: 1))
        await store.turnOff(reason: .person)
        await store.handleSignOut()
        await store.apply(offered())
        #expect(!store.isOn)
        #expect(store.registrationFields(apnsTokenHex: apnsToken.relayHex).relayConsent == nil)
    }

    @Test("signed in again under a changed consent text: the question comes, nothing is consented for the person")
    func signInAgainUnderNewTextAsks() async {
        let store = makeStore()
        await store.apply(offered())
        await store.turnOn()
        _ = fields(store)
        await store.handleSignOut()
        var changed = offered()
        changed.consentTextVersion = "2026-12-b"
        await store.apply(changed)
        #expect(!store.isOn)
        #expect(store.asksRelayQuestion)
        #expect(store.registrationFields(apnsTokenHex: apnsToken.relayHex).relayConsent == nil)
    }

    // MARK: Off stays off

    @Test("switch off: the server's consent false changes nothing, and no wake reads /me")
    func offStaysOff() async throws {
        let calls = HealCallCount()
        let api = ScriptedDocumentsAPI()
        let me = try meAnswer(consent: true, relayState: "bound")
        api.route = { _, _, _ in
            calls.increment()
            return me
        }
        let sent = HealSentBodies()
        let store = healingStore(api: api, sent: sent)
        await store.apply(offered())
        await store.turnOn()
        await store.apply(offered(consent: true, relayState: .bound, envelope: 1))
        await store.turnOff(reason: .person)
        let posted = sent.bodies.count
        let read = calls.value

        await store.healCheck()
        store.noteRegistrationAnswer(.init(consent: false, relayState: .none, reportsRelayState: true))
        await store.apply(offered())
        await Task.yield()
        #expect(calls.value == read, "a wake reads nothing for a relay that is off")
        #expect(!store.isOn)
        #expect(!sent.bodies.dropFirst(posted).contains { $0.relayConsent?.granted == true })
    }

    // MARK: rebind_needed and the silent push

    @Test("silent push or background wake: /me says rebind_needed, a fresh binding goes; a second wake soon after reads nothing")
    func wakeAnswersRebindNeeded() async throws {
        let calls = HealCallCount()
        let api = ScriptedDocumentsAPI()
        let me = try meAnswer(consent: true, relayState: "rebind_needed")
        api.route = { _, path, _ in
            guard path == "/api/auth/me" else { throw HLError.unknown(path) }
            calls.increment()
            return me
        }
        let sent = HealSentBodies()
        let store = healingStore(api: api, sent: sent)
        await store.apply(offered())
        await store.turnOn()
        await store.apply(offered(consent: true, relayState: .bound, envelope: 1))
        let firstKey = try #require(sent.bodies.compactMap(\.relayBinding).first).bindingKey
        clockBox.now = clockBox.now.addingTimeInterval(24 * 60 * 60)
        let posted = sent.bodies.count
        let read = calls.value

        await store.healCheck()
        #expect(calls.value == read + 1)
        let rebinds = sent.bodies.dropFirst(posted).compactMap(\.relayBinding)
        #expect(rebinds.count == 1)
        #expect(rebinds.first?.bindingKey == firstKey, "the key the app holds")
        #expect(rebinds.first?.statement.seq == 2)

        // A second push a minute later: within the spacing, nothing is read.
        clockBox.now = clockBox.now.addingTimeInterval(60)
        await store.healCheck()
        #expect(calls.value == read + 1)
        #expect(sent.bodies.dropFirst(posted).compactMap(\.relayBinding).count == 1)
    }

    @Test("the registration answer says rebind_needed: bound again under the policy")
    func registrationAnswerRebindNeeded() async throws {
        _ = await boundDaysAgo()
        let posts = Counter()
        let store = makeStore(reRegisterCount: posts)
        store.scheduleRebindCheck = { _ in }
        await store.apply(offered(consent: true, relayState: .bound, envelope: 1))
        store.noteRegistrationAnswer(.init(
            transport: .relay,
            envelope: 1,
            consent: true,
            relayState: .rebindNeeded,
            reportsRelayState: true
        ))
        await Task.yield()
        #expect(posts.value == 1)
        #expect(try #require(fields(store).relayBinding).statement.seq == 2)
    }
}

/// The bodies a healing store posted.
@MainActor
final class HealSentBodies {
    var bodies: [DeviceRegistrationPushFields] = []
}

/// Counts the `/me` reads of a scripted API.
final class HealCallCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.withLock { count }
    }

    func increment() {
        lock.withLock { count += 1 }
    }
}
