import Foundation
@testable import HealthLog
import Testing

/// The Live Activity question: asked in context once the server offers
/// starts, the relay is bound, a medication has its Live Activity on and iOS
/// allows them. A no holds, one more asking after a new medication, and a
/// wish stored by 322 or 323 is granted without a question.
extension PushRelayStoreTests {
    typealias QuestionGate = RelayLiveActivityQuestionGate

    var questionReady: QuestionGate.State {
        .init(available: true, bound: true, activitiesAllowed: true, medicationIds: ["lisinopril"])
    }

    @Test("the gate: everything in place and never answered asks; each missing condition alone keeps it away")
    func questionConditions() {
        #expect(QuestionGate.asks(questionReady))
        var state = questionReady
        state.available = false
        #expect(!QuestionGate.asks(state), "the server offers no start, or the relay is off")
        state = questionReady
        state.bound = false
        #expect(!QuestionGate.asks(state), "not bound")
        state = questionReady
        state.activitiesAllowed = false
        #expect(!QuestionGate.asks(state), "iOS does not allow Live Activities")
        state = questionReady
        state.medicationIds = []
        #expect(!QuestionGate.asks(state), "no medication with a Live Activity")
        state = questionReady
        state.consented = true
        #expect(!QuestionGate.asks(state), "consent given")
        state = questionReady
        state.wished = true
        #expect(!QuestionGate.asks(state), "a stored wish is granted, not asked")
    }

    @Test("the gate: a no holds for the same or fewer medications; a new one asks once more; a final no never")
    func questionDecline() {
        var state = questionReady
        state.medicationIds = ["trulicity", "lisinopril"]
        state.decline = .init(medicationIds: ["trulicity", "lisinopril"], isFinal: false)
        #expect(!QuestionGate.asks(state))
        state.medicationIds = ["lisinopril"]
        #expect(!QuestionGate.asks(state))
        state.medicationIds = ["trulicity", "lisinopril", "third"]
        #expect(QuestionGate.asks(state))
        state.decline?.isFinal = true
        #expect(!QuestionGate.asks(state))
    }

    /// Relay on and bound since a build without the wish (319 to 321), the
    /// server offers only `end`: the installation the finding describes.
    func boundStoreWithoutWish() async -> PushRelayStore {
        let store = makeStore()
        store.liveActivityFeature = { true }
        await store.apply(offered())
        await store.turnOn()
        _ = fields(store)
        await store.apply(offered(consent: true, relayState: .bound, envelope: 1))
        return store
    }

    @Test("update path: the server offers start later; the bound device is asked, and Allow sends consent and start token at once")
    func questionAfterLateOffer() async {
        let store = await boundStoreWithoutWish()
        await store.notePushToStartToken(startToken)
        #expect(!store.asksLiveActivityQuestion(medicationIds: ["lisinopril"], activitiesAllowed: true), "only end offered")

        let posts = Counter()
        let relaunched = await relaunchedStore(reRegisterCount: posts)
        await relaunched.apply(liveActivityOffered())
        #expect(!relaunched.liveActivityUpdatesOn, "no wish: nothing is granted by itself")
        #expect(relaunched.asksLiveActivityQuestion(medicationIds: ["lisinopril"], activitiesAllowed: true))
        #expect(!relaunched.asksLiveActivityQuestion(medicationIds: [], activitiesAllowed: true))
        #expect(!relaunched.asksLiveActivityQuestion(medicationIds: ["lisinopril"], activitiesAllowed: false))

        let before = posts.value
        await relaunched.allowLiveActivityFromQuestion()
        #expect(relaunched.liveActivityUpdatesOn)
        #expect(posts.value == before + 1, "the registration goes out at once")
        let body = fields(relaunched)
        #expect(body.liveActivityConsent != nil)
        #expect(body.liveActivityStart.flatMap { $0 }?.token == startToken)
        #expect(!relaunched.asksLiveActivityQuestion(medicationIds: ["lisinopril"], activitiesAllowed: true))
    }

    @Test("an unbound device is not asked")
    func questionNeedsBinding() async {
        let store = await boundStoreWithoutWish()
        var unbound = liveActivityOffered()
        unbound.device?.relayState = .rebindNeeded
        await store.apply(unbound)
        #expect(!store.asksLiveActivityQuestion(medicationIds: ["lisinopril"], activitiesAllowed: true))
    }

    @Test("Not now is stored and survives a relaunch; a new medication asks once more, then never")
    func notNowIsRemembered() async {
        let store = await boundStoreWithoutWish()
        await store.apply(liveActivityOffered())
        store.answerLiveActivityNotNow(medicationIds: ["lisinopril"])
        #expect(!store.asksLiveActivityQuestion(medicationIds: ["lisinopril"], activitiesAllowed: true))

        let relaunched = await relaunchedStore()
        await relaunched.apply(liveActivityOffered())
        #expect(!relaunched.asksLiveActivityQuestion(medicationIds: ["lisinopril"], activitiesAllowed: true))
        #expect(!relaunched.liveActivityUpdatesOn)
        #expect(fields(relaunched).liveActivityConsent == nil, "a no sends nothing")

        // Trulicity's Live Activity is switched on: the one second asking.
        #expect(relaunched.asksLiveActivityQuestion(medicationIds: ["trulicity", "lisinopril"], activitiesAllowed: true))
        relaunched.answerLiveActivityNotNow(medicationIds: ["trulicity", "lisinopril"])
        #expect(relaunched.liveActivityDecline?.isFinal == true)
        #expect(!relaunched.asksLiveActivityQuestion(medicationIds: ["trulicity", "lisinopril", "third"], activitiesAllowed: true))
    }

    @Test("the switch in Settings stays the way back, and switching it off is a no that holds")
    func settingsSwitchAfterNo() async {
        let store = await boundStoreWithoutWish()
        await store.apply(liveActivityOffered())
        store.answerLiveActivityNotNow(medicationIds: ["lisinopril"])
        await store.setLiveActivityUpdates(true)
        #expect(store.liveActivityUpdatesOn)
        #expect(fields(store).liveActivityConsent != nil)
        await store.setLiveActivityUpdates(false)
        #expect(!store.asksLiveActivityQuestion(medicationIds: ["trulicity", "lisinopril"], activitiesAllowed: true))
    }

    @Test("update path: a wish stored by 322 or 323 is granted without a question")
    func storedWishIsGrantedSilently() async {
        let earlier = makeStore()
        earlier.liveActivityFeature = { true }
        await earlier.apply(offered())
        await earlier.turnOn(liveActivityUpdates: true)
        _ = fields(earlier)
        #expect(defaults.bool(forKey: "hl.pushRelay.acct.liveActivityWanted"), "the wish, by its stored name")

        let store = await relaunchedStore()
        var endOnly = offered(consent: true, relayState: .bound, envelope: 1)
        endOnly.liveActivityConsentTextVersion = "2026-11-21"
        await store.apply(endOnly)
        #expect(!store.asksLiveActivityQuestion(medicationIds: ["lisinopril"], activitiesAllowed: true))
        await store.apply(liveActivityOffered())
        #expect(store.liveActivityUpdatesOn)
        #expect(!store.asksLiveActivityQuestion(medicationIds: ["lisinopril"], activitiesAllowed: true))
        #expect(fields(store).liveActivityConsent != nil)
    }
}
