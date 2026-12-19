// swiftlint:disable force_unwrapping
import Foundation
@testable import HealthLog
import Testing

/// Device finding 25.11.: the current device row had no push-to-start token
/// and no Live Activity consent. iOS reports the token when it changes, not
/// on every launch; the store kept it in memory and counted it as sent per
/// account, so a row that came later never heard it.
extension PushRelayStoreTests {
    var startToken: String {
        Data(repeating: 0x2E, count: 32).relayHex
    }

    /// A launch after the first: the same defaults and keyring, no token
    /// from iOS.
    func relaunchedStore(reRegisterCount: Counter = Counter()) async -> PushRelayStore {
        let store = makeStore(reRegisterCount: reRegisterCount)
        store.liveActivityFeature = { true }
        return store
    }

    @Test("the push-to-start token outlives the process and goes out once in the next launch")
    func startTokenAfterRelaunch() async throws {
        let first = await turnedOnStore()
        await first.setLiveActivityUpdates(true)
        await first.notePushToStartToken(startToken)
        #expect(fields(first).liveActivityStart.flatMap { $0 }?.token == startToken)
        #expect(fields(first).liveActivityStart == nil, "the same launch: not again")

        let second = await relaunchedStore()
        await second.apply(liveActivityOffered())
        #expect(second.pushToStartToken == startToken, "read from disk, iOS sent nothing")
        let again = try #require(fields(second).liveActivityStart.flatMap { $0 })
        #expect(again.token == startToken)
        #expect(fields(second).liveActivityStart == nil, "once per launch")
    }

    @Test("a body with a new binding or a consent carries the start token again")
    func startTokenWithRenewedBinding() async {
        let store = await turnedOnStore()
        await store.setLiveActivityUpdates(true)
        await store.notePushToStartToken(startToken)
        _ = fields(store)
        #expect(fields(store).liveActivityStart == nil)

        // The relay did not take the consent: after the pause it is due
        // again (#241), the token rides along.
        clockBox.now = clockBox.now.addingTimeInterval(PushRelayStore.liveActivityConsentRetryPause)
        await store.apply(liveActivityOffered())
        let withConsent = fields(store)
        #expect(withConsent.liveActivityConsent != nil)
        #expect(withConsent.liveActivityStart.flatMap { $0 }?.token == startToken)

        // "Connect again": a new binding, a row that may be new.
        await store.reconnect()
        let withBinding = fields(store)
        #expect(withBinding.relayBinding != nil)
        #expect(withBinding.liveActivityStart.flatMap { $0 }?.token == startToken)
    }

    @Test("update path: start is offered later; consent and start token follow with the next /me, without a new token from iOS")
    func lateStartCapability() async {
        // The installation as the server found it: relay on with "Turn on"
        // (both consents wished), the server offers only `end`, iOS reported
        // the token once.
        let earlier = makeStore()
        earlier.liveActivityFeature = { true }
        await earlier.apply(offered())
        await earlier.turnOn(liveActivityUpdates: true)
        await earlier.notePushToStartToken(startToken)
        let before = fields(earlier)
        #expect(before.liveActivityConsent == nil)
        #expect(before.liveActivityStart == nil)
        #expect(!earlier.liveActivityUpdatesOn)

        // A later launch; the operator has switched Live Activities on.
        let posts = Counter()
        let store = await relaunchedStore(reRegisterCount: posts)
        await store.apply(liveActivityOffered())
        #expect(store.liveActivityUpdatesOn, "the waiting wish is granted")
        #expect(posts.value == 1, "the registration goes out at once")
        let body = fields(store)
        #expect(body.liveActivityConsent != nil)
        #expect(body.liveActivityStart.flatMap { $0 }?.token == startToken)
    }

    @Test("sign-out and another account: the installation's token is sent for the new account's row")
    func startTokenIsPerInstallation() async {
        let store = await turnedOnStore()
        await store.setLiveActivityUpdates(true)
        await store.notePushToStartToken(startToken)
        _ = fields(store)
        await store.turnOff(reason: .person)
        #expect(store.pushToStartToken == startToken, "turning the relay off keeps the device's token")
        _ = fields(store)

        await store.apply(offered())
        await store.turnOn()
        _ = fields(store)
        await store.apply(liveActivityOffered())
        await store.setLiveActivityUpdates(true)
        #expect(fields(store).liveActivityStart.flatMap { $0 }?.token == startToken)
    }

    @Test("#196: a running relay Activity with a start id and the device's start token go in one body after a relaunch")
    func startTokenBesideStartId() async {
        let first = await turnedOnStore()
        await first.setLiveActivityUpdates(true)
        await first.notePushToStartToken(startToken)
        _ = fields(first)

        // The launch after: the observer reads the running Activity's token
        // and its `s` (a 1.49 id, `las-` and 26 characters; never parsed).
        let store = await relaunchedStore()
        await store.apply(liveActivityOffered())
        let update = Data(repeating: 0x3E, count: 32).relayHex
        let startId = "las-01JD8X2M4Q7R9T3V5W6Y8Z0ABC"
        await store.noteRelayStartedActivityTokens([update], startIds: [update: startId])
        let body = fields(store)
        #expect(body.liveActivityStart.flatMap { $0 }?.token == startToken, "one start token per device row, start id or not")
        #expect(body.relayStartedActivities.map(\.startId) == [startId])
    }
}
