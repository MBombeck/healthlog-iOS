import Foundation
@testable import HealthLog
import Observation
import Testing

/// Device test of 1.7.0 (319): the relay question replaces the dashboard
/// card, "Turn on" is one decision for relay and Live Activity updates, and
/// whoever answered the card is not asked again. Plus the gate that stayed
/// locked after sign-in: `/me` lands before `/api/version`.
extension PushRelayStoreTests {
    // MARK: Update path

    @Test("update path: an account that answered the 319 card with Not now is not asked again")
    func cardAnsweredIsNotAskedAgain() async {
        // What `answerNotNow()` of the card wrote, by its stored name.
        defaults.set(true, forKey: "hl.pushRelay.acct.answered")
        let store = makeStore()
        await store.apply(offered())
        #expect(!store.asksRelayQuestion)
    }

    @Test("update path: an account that turned the relay on with the card is not asked again")
    func cardTurnedOnIsNotAskedAgain() async {
        let first = makeStore()
        await first.apply(offered())
        await first.turnOn()
        let relaunched = makeStore()
        await relaunched.apply(offered(consent: true, relayState: .bound, envelope: 1))
        #expect(!relaunched.asksRelayQuestion)
        #expect(relaunched.isOn)
    }

    @Test("Not now in the question answers for this account for good")
    func notNowIsFinal() async {
        let store = makeStore()
        await store.apply(offered())
        #expect(store.asksRelayQuestion)
        store.answerNotNow()
        let relaunched = makeStore()
        await relaunched.apply(offered())
        #expect(!relaunched.asksRelayQuestion)
        #expect(!relaunched.isOn)
    }

    // MARK: One decision

    @Test("Turn on with the gate open: relay and Live Activity consent go together")
    func turnOnGrantsBoth() async {
        let store = makeStore()
        store.liveActivityFeature = { true }
        await store.apply(liveActivityOffered())
        await store.turnOn(liveActivityUpdates: true)
        #expect(store.isOn)
        #expect(store.liveActivityUpdatesOn)
        let body = fields(store)
        #expect(body.relayConsent != nil)
        #expect(body.liveActivityConsent != nil)
        #expect(!store.asksRelayQuestion)
    }

    @Test("Turn on before /api/version was read: Live Activity follows once the features land")
    func turnOnBeforeFeaturesGrantsLater() async {
        let counter = Counter()
        let store = makeStore(reRegisterCount: counter)
        let featureRecorded = Counter()
        store.liveActivityFeature = { featureRecorded.value > 0 }
        await store.apply(liveActivityOffered())
        await store.turnOn(liveActivityUpdates: true)
        #expect(store.isOn)
        #expect(!store.liveActivityUpdatesOn, "the gate is still closed")
        _ = fields(store)
        let before = counter.value
        featureRecorded.value = 1
        await store.serverFeaturesRecorded()
        #expect(store.liveActivityUpdatesOn)
        #expect(counter.value == before + 1, "the consent is sent at once")
        #expect(fields(store).liveActivityConsent != nil)
    }

    @Test("the waiting wish is granted from a later /me reading as well, and survives a relaunch")
    func wishSurvivesRelaunch() async {
        let store = makeStore()
        store.liveActivityFeature = { false }
        await store.apply(liveActivityOffered())
        await store.turnOn(liveActivityUpdates: true)
        #expect(!store.liveActivityUpdatesOn)
        let relaunched = makeStore()
        relaunched.liveActivityFeature = { true }
        await relaunched.apply(liveActivityOffered())
        #expect(relaunched.liveActivityUpdatesOn)
    }

    @Test("switching Live Activity off drops a waiting wish; Settings keeps the fine control")
    func switchingOffDropsWish() async {
        let store = makeStore()
        let feature = Counter()
        store.liveActivityFeature = { feature.value > 0 }
        await store.apply(liveActivityOffered())
        await store.turnOn(liveActivityUpdates: true)
        await store.setLiveActivityUpdates(false)
        feature.value = 1
        await store.serverFeaturesRecorded()
        #expect(!store.liveActivityUpdatesOn)
    }

    @Test("recording the features is observed, so a screen reads the Live Activity gate again")
    func featuresRecordedIsObserved() async {
        let store = makeStore()
        let feature = Counter()
        store.liveActivityFeature = { feature.value > 0 }
        await store.apply(liveActivityOffered())
        let changed = Counter()
        withObservationTracking {
            _ = store.liveActivityUpdatesOffered
        } onChange: {
            Task { @MainActor in changed.value += 1 }
        }
        #expect(!store.liveActivityUpdatesOffered)
        feature.value = 1
        await store.serverFeaturesRecorded()
        await Task.yield()
        #expect(changed.value == 1)
        #expect(store.liveActivityUpdatesOffered)
    }

    // MARK: Server 1.49 answers, decoded as the app decodes them

    @Test("server 1.49 /api/version and /me open the Live Activity gate for a relay that is on")
    func server149OpensGate() async throws {
        let version = Data(
            #"{"data":{"version":"1.49.0","features":["push.relay","push.live-activity-relay","day.dose-offset"]},"error":null}"#
                .utf8
        )
        let info = try #require(try JSONDecoder.hlDefault.decode(APIEnvelope<ServerVersionInfo>.self, from: version).data)
        RelayFeatures.record(info.features, defaults: defaults)
        let key = sender.publicKey.rawRepresentation.relayBase64URL
        let me = Data("""
        {"data":{"id":"u","push":{"relay":{"available":true,"offered":true,"state":"ok","host":"\(HLPushRelayKeys.host)",
        "instanceId":"\(instanceId)","senderKeys":[{"publicKey":"\(key)","status":"current"}],"envelopeVersions":[1],
        "liveActivity":["end","start","update"],"liveActivityConsentTextVersion":"2026-11-21","consentTextVersion":"2026-11-a"},
        "device":{"transport":"relay","envelope":1,"consent":true,"relayState":"bound","intakeSync":"ok","liveActivityConsent":false}}},
        "error":null}
        """.utf8)
        let relay = try #require(try JSONDecoder.hlDefault.decode(APIEnvelope<AuthMeRelay>.self, from: me).data)
        #expect(relay.relay.isUsable)
        #expect(relay.relay.liveActivity.contains("start"))
        let store = makeStore()
        let features = defaults
        store.liveActivityFeature = { RelayFeatures.contains(RelayFeatures.liveActivityRelay, defaults: features) }
        await store.apply(offered())
        await store.turnOn()
        await store.apply(relay.relay)
        #expect(store.liveActivityUpdatesAvailable)
    }

    // MARK: Where the question is asked

    @Test("the sheet waits for the AI consent sheet and for any shell sheet")
    func questionGateOrder() {
        #expect(RelayQuestionGate.asks(relayAsks: true, aiConsentUp: false, shellSheetsIdle: true))
        #expect(!RelayQuestionGate.asks(relayAsks: true, aiConsentUp: true, shellSheetsIdle: true))
        #expect(!RelayQuestionGate.asks(relayAsks: true, aiConsentUp: false, shellSheetsIdle: false))
        #expect(!RelayQuestionGate.asks(relayAsks: false, aiConsentUp: false, shellSheetsIdle: true))
    }
}
