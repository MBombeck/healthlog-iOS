import Foundation
@testable import HealthLog
import Testing

/// #196 (server 1.50, HealthLog#1525, `push.live-activity-token-state`):
/// `push.device.liveActivityStartToken` and `liveActivityPushToken` say whether
/// the server holds the Live Activity tokens. With the key the app sends them
/// again only when the server says no or the token changed, instead of once
/// per launch. Without the key everything stays as in 1.49.
extension PushRelayStoreTests {
    /// The relay on with Live Activity updates the relay took, and the
    /// server's word on the two tokens.
    func tokenStateOffered(start: Bool?, push: Bool? = nil) -> RelayCapability {
        var capability = liveActivityOffered()
        capability.device?.liveActivityConsent = true
        capability.device?.liveActivityStartTokenHeld = start
        capability.device?.liveActivityPushTokenHeld = push
        return capability
    }

    /// The first launch sent the start token; the next one starts here.
    func relaunchAfterStartTokenWasSent(tokenState: Bool) async -> PushRelayStore {
        let first = await turnedOnStore()
        await first.setLiveActivityUpdates(true)
        await first.notePushToStartToken(startToken)
        _ = fields(first)
        let next = await relaunchedStore()
        next.liveActivityTokenStateFeature = { tokenState }
        return next
    }

    @Test("#196: the block's two booleans are read; a server without them says nothing")
    func parsesTokenState() {
        let me = RelayCapability.parse(me: ["push": ["device": [
            "relayState": "bound", "liveActivityStartToken": true, "liveActivityPushToken": false
        ]]])
        #expect(me.device?.liveActivityStartTokenHeld == true)
        #expect(me.device?.liveActivityPushTokenHeld == false)
        let older = RelayCapability.parse(me: ["push": ["device": ["relayState": "bound"]]])
        #expect(older.device?.liveActivityStartTokenHeld == nil)
        #expect(older.device?.liveActivityPushTokenHeld == nil)
        let odd = RelayCapability.parse(me: ["push": ["device": ["liveActivityStartToken": "yes"]]])
        #expect(odd.device?.liveActivityStartTokenHeld == nil, "only a boolean counts")
    }

    @Test("#196: the server holds the start token, so a relaunch does not send it again")
    func heldStartTokenStaysHome() async {
        let store = await relaunchAfterStartTokenWasSent(tokenState: true)
        await store.apply(tokenStateOffered(start: true))
        #expect(fields(store).liveActivityStart == nil)
    }

    @Test("update path: without the key the start token goes once per launch, whatever the block says")
    func withoutKeyAsBefore() async throws {
        let store = await relaunchAfterStartTokenWasSent(tokenState: false)
        await store.apply(tokenStateOffered(start: true))
        let again = try #require(fields(store).liveActivityStart.flatMap { $0 })
        #expect(again.token == startToken)
        #expect(fields(store).liveActivityStart == nil, "still once per launch")
    }

    @Test("#196: a block that does not say counts as not held")
    func unknownStateSends() async {
        let store = await relaunchAfterStartTokenWasSent(tokenState: true)
        await store.apply(tokenStateOffered(start: nil))
        #expect(fields(store).liveActivityStart.flatMap { $0 }?.token == startToken)
    }

    @Test("#196: the server says no, so the start token goes again in the same launch, once per reading")
    func missingStartTokenResends() async {
        let posts = Counter()
        let store = makeStore(reRegisterCount: posts)
        store.liveActivityFeature = { true }
        store.liveActivityTokenStateFeature = { true }
        await store.apply(offered())
        await store.turnOn()
        _ = fields(store)
        await store.apply(tokenStateOffered(start: true))
        await store.setLiveActivityUpdates(true)
        await store.notePushToStartToken(startToken)
        _ = fields(store)
        #expect(fields(store).liveActivityStart == nil)

        let before = posts.value
        await store.apply(tokenStateOffered(start: false))
        #expect(posts.value == before + 1, "the reading asks for a registration")
        #expect(fields(store).liveActivityStart.flatMap { $0 }?.token == startToken)
        // The registration answer still says no: no second post from it.
        store.noteRegistrationAnswer(tokenStateOffered(start: false).device)
        #expect(fields(store).liveActivityStart == nil)
    }

    /// The relay on, Live Activity updates on, the start token sent and held.
    func storeWithHeldStartToken(reRegisterCount: Counter) async -> PushRelayStore {
        let store = makeStore(reRegisterCount: reRegisterCount)
        store.liveActivityFeature = { true }
        store.liveActivityTokenStateFeature = { true }
        await store.apply(offered())
        await store.turnOn()
        _ = fields(store)
        await store.apply(tokenStateOffered(start: true))
        await store.setLiveActivityUpdates(true)
        await store.notePushToStartToken(startToken)
        _ = fields(store)
        return store
    }

    @Test("review 331: /me says no on every reading: one registration per token and day, not one per foreground")
    func permanentNoIsBraked() async {
        let posts = Counter()
        let store = await storeWithHeldStartToken(reRegisterCount: posts)

        let before = posts.value
        await store.apply(tokenStateOffered(start: false))
        #expect(posts.value == before + 1, "the first no sends the token again")
        #expect(fields(store).liveActivityStart.flatMap { $0 }?.token == startToken)

        // The server took it and still says no, reading after reading.
        for _ in 0 ..< 6 {
            clockBox.now = clockBox.now.addingTimeInterval(10 * 60)
            await store.apply(tokenStateOffered(start: false))
            #expect(fields(store).liveActivityStart == nil)
        }
        #expect(posts.value == before + 1, "no registration per reading")

        clockBox.now = clockBox.now.addingTimeInterval(LiveActivityResendBrake.interval)
        await store.apply(tokenStateOffered(start: false))
        #expect(posts.value == before + 2, "a day later the question is asked once more")
        #expect(fields(store).liveActivityStart.flatMap { $0 }?.token == startToken)
    }

    @Test("review 331: a new start token goes at once although the day's resend of the old one is spent")
    func brakeIsPerToken() async {
        let posts = Counter()
        let store = await storeWithHeldStartToken(reRegisterCount: posts)
        await store.apply(tokenStateOffered(start: false))
        _ = fields(store)
        let newToken = Data(repeating: 0x4E, count: 32).relayHex
        await store.notePushToStartToken(newToken)
        #expect(fields(store).liveActivityStart.flatMap { $0 }?.token == newToken)

        let before = posts.value
        await store.apply(tokenStateOffered(start: false))
        #expect(posts.value == before + 1, "the server's no on the new token is answered once")
    }

    @Test("review 331: a relaunch the same day does not send the token the server keeps refusing again")
    func brakeSurvivesARelaunch() async {
        let posts = Counter()
        let store = await storeWithHeldStartToken(reRegisterCount: posts)
        await store.apply(tokenStateOffered(start: false))
        #expect(fields(store).liveActivityStart.flatMap { $0 }?.token == startToken)

        let next = await relaunchedStore()
        next.liveActivityTokenStateFeature = { true }
        await next.apply(tokenStateOffered(start: false))
        #expect(fields(next).liveActivityStart == nil, "today's resend is spent")
        // A day later the question is asked once more.
        clockBox.now = clockBox.now.addingTimeInterval(LiveActivityResendBrake.interval)
        await next.apply(tokenStateOffered(start: false))
        #expect(fields(next).liveActivityStart.flatMap { $0 }?.token == startToken)
    }

    @Test("the brake: once per token inside a day, a new token and a clock that went back are not held")
    func brakeRule() throws {
        let defaults = try #require(UserDefaults(suiteName: "test.la.brake.\(UUID().uuidString)"))
        let brake = LiveActivityResendBrake(defaults: defaults, key: "brake")
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        #expect(brake.take(token: "aa", now: now))
        #expect(!brake.take(token: "aa", now: now.addingTimeInterval(3600)))
        #expect(brake.isSpent(token: "aa", now: now.addingTimeInterval(LiveActivityResendBrake.interval - 1)))
        #expect(brake.take(token: "aa", now: now.addingTimeInterval(LiveActivityResendBrake.interval)))
        #expect(brake.take(token: "bb", now: now))
        #expect(!brake.isSpent(token: "aa", now: now), "the brake holds one token: the newest")
        #expect(!brake.isSpent(token: "bb", now: now.addingTimeInterval(-60)), "a clock that went back holds nothing back")
        #expect(defaults.string(forKey: "brake.token") != "bb", "a hash, never the token")
    }

    @Test("#196: a changed start token goes even while the server holds the old one")
    func changedStartTokenSends() async {
        let store = await relaunchAfterStartTokenWasSent(tokenState: true)
        await store.apply(tokenStateOffered(start: true))
        let newToken = Data(repeating: 0x4F, count: 32).relayHex
        await store.notePushToStartToken(newToken)
        #expect(fields(store).liveActivityStart.flatMap { $0 }?.token == newToken)
    }

    @Test("#196: the direct path's token is asked for again only on a no, behind the key")
    func directTokenMissing() async {
        let calls = Counter()
        let store = makeStore()
        store.onLiveActivityPushTokenMissing = { calls.value += 1 }
        await store.apply(tokenStateOffered(start: nil, push: false))
        #expect(calls.value == 0, "without the key nothing is asked")
        #expect(store.serverHoldsLiveActivityPushToken == nil)

        store.liveActivityTokenStateFeature = { true }
        await store.apply(tokenStateOffered(start: nil, push: true))
        #expect(calls.value == 0)
        #expect(store.serverHoldsLiveActivityPushToken == true)
        await store.apply(tokenStateOffered(start: nil, push: nil))
        #expect(calls.value == 0, "a block that does not say asks nothing")
        await store.apply(tokenStateOffered(start: nil, push: false))
        #expect(calls.value == 1)
        #expect(store.serverHoldsLiveActivityPushToken == false)
    }
}

@Suite("#196: when an unchanged registration still goes for its Live Activity token")
@MainActor
struct LiveActivityLaunchPostTests {
    private typealias Service = NotificationService

    private func state(direct: String?) -> Service.RegistrationState {
        Service.RegistrationState(
            tokenHex: String(repeating: "a", count: 64),
            env: .sandbox,
            liveActivityPushToken: direct,
            liveActivityTokens: nil,
            pushFingerprint: ""
        )
    }

    private let direct = String(repeating: "b", count: 64)

    @Test("without the key, or when the server did not say: once per launch, as before")
    func asBefore() {
        #expect(Service.owesLiveActivityPost(
            state(direct: direct), pushFields: .init(), firstThisLaunch: true, serverHoldsPushToken: nil, owed: false
        ))
        #expect(!Service.owesLiveActivityPost(
            state(direct: direct), pushFields: .init(), firstThisLaunch: false, serverHoldsPushToken: nil, owed: false
        ))
        #expect(!Service.owesLiveActivityPost(
            state(direct: nil), pushFields: .init(), firstThisLaunch: true, serverHoldsPushToken: nil, owed: false
        ))
    }

    @Test("the server holds it: the launch does not post it; a no posts it again")
    func serverWord() {
        #expect(!Service.owesLiveActivityPost(
            state(direct: direct), pushFields: .init(), firstThisLaunch: true, serverHoldsPushToken: true, owed: false
        ))
        #expect(Service.owesLiveActivityPost(
            state(direct: direct), pushFields: .init(), firstThisLaunch: true, serverHoldsPushToken: false, owed: false
        ))
        #expect(Service.owesLiveActivityPost(
            state(direct: direct), pushFields: .init(), firstThisLaunch: false, serverHoldsPushToken: false, owed: true
        ))
        #expect(!Service.owesLiveActivityPost(
            state(direct: nil), pushFields: .init(), firstThisLaunch: false, serverHoldsPushToken: false, owed: true
        ), "nothing to send")
    }

    @Test("a start statement the store found due goes with the launch's first registration")
    func startStatement() {
        var fields = DeviceRegistrationPushFields()
        fields.liveActivityStart = .some(RelayLiveActivityStart(
            token: String(repeating: "c", count: 64),
            statement: .init(instanceId: "i", tokenTag: "t", laTokenTag: "l", iat: 1),
            signature: "s"
        ))
        #expect(Service.owesLiveActivityPost(
            state(direct: nil), pushFields: fields, firstThisLaunch: true, serverHoldsPushToken: true, owed: false
        ))
        #expect(!Service.owesLiveActivityPost(
            state(direct: nil), pushFields: fields, firstThisLaunch: false, serverHoldsPushToken: true, owed: false
        ))
    }
}
