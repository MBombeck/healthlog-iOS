import Foundation
@testable import HealthLog
import Testing

/// #241 (server HealthLog#2117): the relay keeps the Live Activity
/// consent per binding and the server never replays one. A new binding
/// carries a freshly signed consent in the same body; a bound device the
/// server reports with `liveActivityConsent: false` signs it again once, then
/// waits. The switch is the person's and stays as it is.
extension PushRelayStoreTests {
    /// The relay is on and bound, Live Activity updates are on, and the relay
    /// took the consent.
    func consentedStore(reRegisterCount: Counter = Counter()) async -> PushRelayStore {
        let store = makeStore(reRegisterCount: reRegisterCount)
        store.liveActivityFeature = { true }
        store.scheduleRebindCheck = { _ in }
        await store.apply(liveActivityOffered())
        await store.turnOn(liveActivityUpdates: true)
        _ = fields(store)
        await store.apply(consentTaken())
        _ = fields(store)
        return store
    }

    func consentTaken() -> RelayCapability {
        var capability = liveActivityOffered()
        capability.device?.liveActivityConsent = true
        return capability
    }

    /// Waits until a `reRegister` the store started in a task has run.
    func settle(_ counter: Counter, past value: Int) async {
        for _ in 0 ..< 50 where counter.value == value {
            await Task.yield()
        }
    }

    @Test("#241: a rebind with the switch on carries a fresh consent in the same body")
    func rebindCarriesConsent() async throws {
        let store = await consentedStore()
        #expect(fields(store).liveActivityConsent == nil, "nothing due while the relay holds it")

        clockBox.now = clockBox.now.addingTimeInterval(2 * 60 * 60)
        var busy = consentTaken()
        busy.device?.relayState = .rebindNeeded
        busy.device?.liveActivityConsent = false
        await store.apply(busy)
        let body = fields(store)
        let binding = try #require(body.relayBinding)
        let consent = try #require(body.liveActivityConsent, "the consent rides the new binding")
        #expect(consent.iat == binding.statement.iat, "signed in the same pass")
        #expect(consent.textVersion == "2026-11-21")

        // The answer right after reads bound and still false: no second body.
        let counter = Counter()
        store.reRegister = { counter.value += 1 }
        var answer = consentTaken()
        answer.device?.liveActivityConsent = false
        store.noteRegistrationAnswer(answer.device)
        await Task.yield()
        await Task.yield()
        #expect(counter.value == 0)
        #expect(store.liveActivityUpdatesOn)
    }

    @Test("#241: a binding the server lost is bound again with the consent in the same body")
    func lostBindingCarriesConsent() async {
        let store = await consentedStore()
        clockBox.now = clockBox.now.addingTimeInterval(2 * 60 * 60)
        var lost = consentTaken()
        lost.device?.relayState = .none
        lost.device?.reportsRelayState = true
        lost.device?.liveActivityConsent = false
        await store.apply(lost)
        let body = fields(store)
        #expect(body.relayBinding != nil)
        #expect(body.liveActivityConsent != nil)
    }

    @Test("#241: a rebind with the switch off carries no consent")
    func rebindWithSwitchOff() async {
        let store = await consentedStore()
        await store.setLiveActivityUpdates(false)
        _ = fields(store)
        clockBox.now = clockBox.now.addingTimeInterval(2 * 60 * 60)
        var busy = consentTaken()
        busy.device?.relayState = .rebindNeeded
        busy.device?.liveActivityConsent = false
        await store.apply(busy)
        let body = fields(store)
        #expect(body.relayBinding != nil)
        #expect(body.liveActivityConsent == nil)
    }

    @Test("#241: false on a bound device signs the consent again exactly once")
    func falseOnBoundSignsOnce() async throws {
        let counter = Counter()
        let store = await consentedStore(reRegisterCount: counter)
        clockBox.now = clockBox.now.addingTimeInterval(2 * 60 * 60)
        let before = counter.value

        var lost = consentTaken()
        lost.device?.liveActivityConsent = false
        await store.apply(lost)
        #expect(counter.value == before + 1, "one registration")
        let body = fields(store)
        let consent = try #require(body.liveActivityConsent)
        #expect(consent.iat == Int64(clockBox.now.timeIntervalSince1970), "a fresh iat")
        #expect(body.relayBinding == nil, "no new binding for it")

        // The answer and the next readings still say false: nothing more.
        store.noteRegistrationAnswer(lost.device)
        await Task.yield()
        await Task.yield()
        clockBox.now = clockBox.now.addingTimeInterval(60)
        await store.apply(lost)
        await store.apply(lost)
        #expect(counter.value == before + 1)
        #expect(fields(store).liveActivityConsent == nil)
        #expect(store.liveActivityUpdatesOn)
    }

    @Test("#241: false in the answer of POST /api/devices signs again once")
    func falseInAnswerSignsOnce() async {
        let counter = Counter()
        let store = await consentedStore(reRegisterCount: counter)
        clockBox.now = clockBox.now.addingTimeInterval(2 * 60 * 60)
        let before = counter.value
        var lost = consentTaken()
        lost.device?.liveActivityConsent = false
        store.noteRegistrationAnswer(lost.device)
        await settle(counter, past: before)
        #expect(counter.value == before + 1)
        #expect(fields(store).liveActivityConsent != nil)
        store.noteRegistrationAnswer(lost.device)
        await Task.yield()
        await Task.yield()
        #expect(counter.value == before + 1)
    }

    @Test("#241: a server that does not name the flag owes nothing")
    func flagMissing() async throws {
        let parsed = try #require(RelayCapability.parseDevice([
            "transport": "relay", "envelope": 1, "consent": true, "relayState": "bound"
        ]))
        #expect(parsed.liveActivityConsent, "absent reads as nothing owed")
        let explicit = try #require(RelayCapability.parseDevice([
            "transport": "relay", "envelope": 1, "consent": true, "relayState": "bound", "liveActivityConsent": false
        ]))
        #expect(!explicit.liveActivityConsent)

        let counter = Counter()
        let store = await consentedStore(reRegisterCount: counter)
        clockBox.now = clockBox.now.addingTimeInterval(2 * 60 * 60)
        let before = counter.value
        var silent = consentTaken()
        silent.device = parsed
        await store.apply(silent)
        store.noteRegistrationAnswer(parsed)
        await Task.yield()
        await Task.yield()
        #expect(counter.value == before)
        #expect(fields(store).liveActivityConsent == nil)
    }

    @Test("#241: with the switch off a false flag sends nothing")
    func switchOffSendsNothing() async {
        let counter = Counter()
        let store = await consentedStore(reRegisterCount: counter)
        await store.setLiveActivityUpdates(false)
        _ = fields(store)
        clockBox.now = clockBox.now.addingTimeInterval(2 * 60 * 60)
        let before = counter.value
        var lost = consentTaken()
        lost.device?.liveActivityConsent = false
        await store.apply(lost)
        store.noteRegistrationAnswer(lost.device)
        await Task.yield()
        await Task.yield()
        #expect(counter.value == before)
        #expect(fields(store).liveActivityConsent == nil)
        #expect(!store.liveActivityUpdatesOn)
    }

    @Test("#241: false never turns the switch off, in memory or on disk")
    func switchIsNotRewritten() async {
        let store = await consentedStore()
        var lost = consentTaken()
        lost.device?.liveActivityConsent = false
        for step in 0 ..< 4 {
            clockBox.now = clockBox.now.addingTimeInterval(Double(step) * 40 * 60)
            await store.apply(lost)
            store.noteRegistrationAnswer(lost.device)
            _ = fields(store)
            #expect(store.liveActivityUpdatesOn)
            #expect(defaults.bool(forKey: store.key("liveActivityUpdates")))
            #expect(fields(store).liveActivityWithdraw == nil, "nothing withdrawn")
        }
    }

    @Test("#241 update path: an installation from before signs once in the next launch, then waits")
    func updatePathSignsOnceAfterLaunch() async {
        // The earlier build: on, Live Activity updates on, consent taken.
        _ = await consentedStore()

        // The new build starts with the same defaults and keyring; the
        // server now reads the consent as missing (rebound on 14.12.).
        let counter = Counter()
        let relaunched = await relaunchedStore(reRegisterCount: counter)
        #expect(relaunched.liveActivityUpdatesOn, "read from disk")
        clockBox.now = clockBox.now.addingTimeInterval(60)
        var lost = consentTaken()
        lost.device?.liveActivityConsent = false
        await relaunched.apply(lost)
        #expect(counter.value == 1)
        let body = fields(relaunched)
        #expect(body.liveActivityConsent != nil)
        #expect(body.relayBinding == nil)
        await relaunched.apply(lost)
        #expect(counter.value == 1)
        #expect(fields(relaunched).liveActivityConsent == nil)

        // An installation whose server still reads true sends nothing new.
        let quiet = Counter()
        let third = await relaunchedStore(reRegisterCount: quiet)
        await third.apply(consentTaken())
        #expect(quiet.value == 0)
        #expect(fields(third).liveActivityConsent == nil)
    }
}
