// swiftlint:disable force_unwrapping
import CryptoKit
import Foundation
@testable import HealthLog
import Testing

// Contract 1.49.0, package D: the relay state the server reports and what the
// device does about it, the device registration (takeover 409, local runway,
// daily binding limit), the consent text version, the operator's decision and
// the server's push diagnostics.

// MARK: - Store

extension PushRelayStoreTests {
    private func rebindNeeded() -> RelayCapability {
        offered(consent: true, relayState: .rebindNeeded, envelope: 1)
    }

    @Test("P0-6: rebind_needed right after turn-on does not leave the relay on without a binding until the next start")
    func rebindNeededRightAfterTurnOn() async {
        var waits: [TimeInterval] = []
        let counter = Counter()
        let store = makeStore(reRegisterCount: counter)
        store.scheduleRebindCheck = { waits.append($0) }
        await store.apply(offered())
        await store.turnOn()
        _ = fields(store)
        // The answer to the registration itself says it: the next attempt is
        // planned from there, not from the next foreground.
        store.noteRegistrationAnswer(rebindNeeded().device)
        #expect(waits == [60])
        #expect(store.isOn)
        #expect(!store.needsReconnect)
        clockBox.now = clockBox.now.addingTimeInterval(61)
        let before = counter.value
        await store.apply(rebindNeeded())
        #expect(counter.value == before + 1, "the fresh binding is posted at once")
        #expect(store.registrationFields(apnsTokenHex: apnsToken.relayHex).relayBinding != nil)
        // Bound: nothing more is signed, and `none` is not read as a block.
        _ = fields(store)
        await store.apply(offered(consent: true, relayState: .bound, envelope: 1))
        #expect(fields(store).relayBinding == nil)
        #expect(store.unavailable == nil)
    }

    @Test("update path: an installation that was told to reconnect by hand binds again by itself, and the cap survives a relaunch")
    func rebindCapSurvivesRelaunch() async {
        let first = makeStore()
        first.scheduleRebindCheck = { _ in }
        await first.apply(offered())
        await first.turnOn()
        _ = fields(first)
        // A build before this one: relay on, `rebind_needed`, no attempt on record.
        clockBox.now = clockBox.now.addingTimeInterval(3 * 24 * 60 * 60)
        let relaunched = makeStore()
        relaunched.scheduleRebindCheck = { _ in }
        await relaunched.apply(rebindNeeded())
        #expect(!relaunched.needsReconnect)
        #expect(fields(relaunched).relayBinding != nil)
        for pause in RelayRebindPolicy.pauses.dropFirst() {
            clockBox.now = clockBox.now.addingTimeInterval(pause)
            await relaunched.apply(rebindNeeded())
            #expect(fields(relaunched).relayBinding != nil)
        }
        clockBox.now = clockBox.now.addingTimeInterval(2 * 60 * 60)
        let again = makeStore()
        again.scheduleRebindCheck = { _ in }
        await again.apply(rebindNeeded())
        #expect(again.needsReconnect, "three automatic bindings in 24 hours, also across launches")
        #expect(fields(again).relayBinding == nil)
        // The next day the count starts over.
        clockBox.now = clockBox.now.addingTimeInterval(24 * 60 * 60)
        await again.apply(rebindNeeded())
        #expect(!again.needsReconnect)
        #expect(fields(again).relayBinding != nil)
    }

    @Test("P0-6: an answered challenge posts a fresh binding at once; an unanswered one does not")
    func challengeAnsweredPostsBinding() async throws {
        let counter = Counter()
        let store = makeStore(reRegisterCount: counter)
        await store.apply(offered())
        await store.turnOn()
        let first = try #require(fields(store).relayBinding)
        await store.apply(offered(consent: true, relayState: .conflict, envelope: 1))
        #expect(fields(store).relayBinding == nil)
        let challenge = Data(repeating: 0x63, count: 32).relayBase64URL
        let push: [AnyHashable: Any] = ["aps": ["content-available": 1], "c": challenge]
        let before = counter.value
        clockBox.now = clockBox.now.addingTimeInterval(5)
        #expect(await store.silentDecision(userInfo: push) == .handled)
        #expect(counter.value == before + 1)
        let fresh = try #require(fields(store).relayBinding)
        #expect(fresh.statement.seq == first.statement.seq + 1)
        #expect(fresh.bindingKey == first.bindingKey)

        // The relay did not take the answer: nothing is posted.
        let (refused, _) = makeStore(answering: 403)
        let refusedCounter = Counter()
        await refused.apply(offered())
        await refused.turnOn()
        _ = fields(refused)
        await refused.apply(offered(consent: true, relayState: .conflict, envelope: 1))
        refused.reRegister = { refusedCounter.value += 1 }
        #expect(await refused.silentDecision(userInfo: push) == .handled)
        #expect(refusedCounter.value == 0)
        #expect(fields(refused).relayBinding == nil)
    }

    @Test("P2-4: the daily binding limit pauses bindings for a day and leaves the relay on")
    func dailyLimitPausesBinding() async {
        let store = makeStore()
        store.scheduleRebindCheck = { _ in }
        await store.apply(offered())
        await store.turnOn()
        let lost = store.registrationFields(apnsTokenHex: apnsToken.relayHex)
        #expect(lost.relayBinding != nil)
        await store.registrationRejected(code: "devices.push.relay_daily_limit")
        store.registrationFailed()
        #expect(store.isOn)
        #expect(store.registrationFields(apnsTokenHex: apnsToken.relayHex).relayBinding == nil, "no further binding today")
        await store.apply(rebindNeeded())
        #expect(!store.needsReconnect, "nothing the person could do about it")
        #expect(store.registrationFields(apnsTokenHex: apnsToken.relayHex).relayBinding == nil)
        clockBox.now = clockBox.now.addingTimeInterval(24 * 60 * 60 + 1)
        #expect(store.registrationFields(apnsTokenHex: apnsToken.relayHex).relayBinding != nil, "the waiting binding goes the next day")
    }

    @Test("P2-5: consent_required (a binding without the consent) asks the person to connect again and leaves the Live Activity consent")
    func consentRequired() async {
        let store = await turnedOnStore()
        await store.setLiveActivityUpdates(true)
        await store.registrationRejected(code: "devices.push.consent_required")
        #expect(store.needsReconnect)
        #expect(store.liveActivityUpdatesOn)
        #expect(store.isOn)
    }

    @Test("P1-4: signed_in_elsewhere is shown until a registration of this account is taken")
    func signedInElsewhere() async {
        let store = makeStore()
        await store.apply(sealing())
        await store.registrationRejected(code: "devices.register.signed_in_elsewhere")
        #expect(store.signedInElsewhere)
        _ = fields(store)
        #expect(!store.signedInElsewhere)
        await store.registrationRejected(code: "devices.register.signed_in_elsewhere")
        await store.handleSignOut()
        #expect(!store.signedInElsewhere)
    }

    // MARK: Consent text version

    @Test(
        "update path: a relay turned on under the old consent text is asked again, keeps its binding, and sends the new version only after Keep on"
    )
    func consentTextChanged() async {
        let first = makeStore()
        await first.apply(offered())
        await first.turnOn()
        _ = fields(first)
        // The update: the server's text is newer than what was accepted.
        var newer = offered(consent: true, relayState: .bound, envelope: 1)
        newer.consentTextVersion = "2026-11-22"
        let counter = Counter()
        let store = makeStore(reRegisterCount: counter)
        await store.apply(newer)
        #expect(store.asksConsentAgain)
        #expect(!store.asksRelayQuestion, "not the first question again")
        #expect(store.isOn, "the binding stays until the person declines")
        #expect(transport.requests.isEmpty)
        let before = fields(store)
        #expect(before.relayConsent == RelayConsentRecord(granted: true, textVersion: "2026-11-a"))
        #expect(before.relayBinding == nil)
        await store.acceptConsentText()
        #expect(counter.value == 1)
        #expect(!store.asksConsentAgain)
        let after = fields(store)
        #expect(after.relayConsent == RelayConsentRecord(granted: true, textVersion: "2026-11-22"))
        #expect(after.relayBinding == nil, "accepting a text is no new binding")
        #expect(before.fingerprint != after.fingerprint, "so the new version is posted")
        // It holds across a relaunch.
        let relaunched = makeStore()
        await relaunched.apply(newer)
        #expect(!relaunched.asksConsentAgain)
    }

    @Test("declining the changed consent text turns the relay off and withdraws the consent")
    func consentTextDeclined() async {
        let store = makeStore()
        await store.apply(offered())
        await store.turnOn()
        _ = fields(store)
        var newer = offered(consent: true, relayState: .bound, envelope: 1)
        newer.consentTextVersion = "2026-11-22"
        await store.apply(newer)
        #expect(store.asksConsentAgain)
        await store.turnOff(reason: .person)
        #expect(!store.asksConsentAgain)
        #expect(!store.asksRelayQuestion, "answered: not asked a third time")
        #expect(fields(store).relayConsent?.granted == false)
        #expect(transport.requests.contains { $0.httpMethod == "DELETE" })
    }

    @Test("a relay that is off is not asked about a changed text, and the same version asks nothing")
    func consentTextUnchanged() async {
        let store = makeStore()
        await store.apply(offered())
        #expect(!store.asksConsentAgain)
        await store.turnOn()
        _ = fields(store)
        await store.apply(offered(consent: true, relayState: .bound, envelope: 1))
        #expect(!store.asksConsentAgain)
    }

    // MARK: Operator decision

    @Test("operatorDecision: only `on` asks the person; an admin with an open decision is pointed to the web once")
    func operatorDecision() async {
        var undecided = offered()
        undecided.operatorDecision = .undecided
        undecided.canDecide = true
        let store = makeStore()
        await store.apply(undecided)
        #expect(!store.asksRelayQuestion)
        #expect(store.asksOperatorQuestion)
        #expect(store.showsSettings, "the settings row stays while the decision is open")
        store.answerOperatorQuestion()
        #expect(!store.asksOperatorQuestion)
        let relaunched = makeStore()
        await relaunched.apply(undecided)
        #expect(!relaunched.asksOperatorQuestion, "asked once")
        #expect(relaunched.capability.asksOperator)

        var member = undecided
        member.canDecide = false
        let other = makeStore()
        await other.apply(member)
        #expect(!other.capability.asksOperator)
        #expect(!other.asksRelayQuestion)

        var off = offered()
        off.operatorDecision = .off
        await other.apply(off)
        #expect(!other.asksRelayQuestion)

        var on = offered()
        on.operatorDecision = .on
        on.canDecide = true
        await other.apply(on)
        #expect(other.asksRelayQuestion)
        #expect(!other.asksOperatorQuestion)
    }

    @Test("update path: a server that names no operator decision asks exactly as before")
    func operatorDecisionAbsent() async {
        let store = makeStore()
        await store.apply(offered())
        #expect(store.capability.operatorDecision == nil)
        #expect(store.asksRelayQuestion)
        #expect(!store.asksOperatorQuestion)
    }

    // MARK: Live Activity consent

    @Test("P1-10, #241: a consent the relay did not take goes again once after the pause, never in a loop")
    func liveActivityConsentResent() async throws {
        let counter = Counter()
        let store = makeStore(reRegisterCount: counter)
        store.liveActivityFeature = { true }
        await store.apply(liveActivityOffered())
        await store.turnOn(liveActivityUpdates: true)
        let sent = fields(store)
        #expect(sent.liveActivityConsent != nil)
        #expect(fields(store).liveActivityConsent == nil, "sent once")
        let before = counter.value
        // The answer: bound, but the consent did not count. Not at once.
        clockBox.now = clockBox.now.addingTimeInterval(2)
        store.noteRegistrationAnswer(liveActivityOffered().device)
        await Task.yield()
        await Task.yield()
        #expect(counter.value == before)
        await store.apply(liveActivityOffered())
        #expect(counter.value == before, "a reading inside the pause sends nothing either")
        #expect(fields(store).liveActivityConsent == nil)
        // The next `/me` reading after the pause sends it once more.
        clockBox.now = clockBox.now.addingTimeInterval(PushRelayStore.liveActivityConsentRetryPause)
        await store.apply(liveActivityOffered())
        #expect(counter.value == before + 1)
        let again = fields(store)
        let consent = try #require(again.liveActivityConsent)
        #expect(consent.iat > (sent.liveActivityConsent?.iat ?? 0), "a fresh iat")
        #expect(again.fingerprint != sent.fingerprint, "not mistaken for the first one by the dedup")
        // Still false in the answer to the resend: no loop.
        store.noteRegistrationAnswer(liveActivityOffered().device)
        await Task.yield()
        await Task.yield()
        #expect(counter.value == before + 1)
        // Accepted: nothing more.
        clockBox.now = clockBox.now.addingTimeInterval(PushRelayStore.liveActivityConsentRetryPause)
        var accepted = liveActivityOffered()
        accepted.device?.liveActivityConsent = true
        await store.apply(accepted)
        #expect(counter.value == before + 1)
        #expect(fields(store).liveActivityConsent == nil)
    }

    @Test("P1-10: while the device is not bound the consent waits")
    func liveActivityConsentWaitsForBound() async {
        let counter = Counter()
        let store = makeStore(reRegisterCount: counter)
        store.scheduleRebindCheck = { _ in }
        store.liveActivityFeature = { true }
        await store.apply(liveActivityOffered())
        await store.turnOn(liveActivityUpdates: true)
        _ = fields(store)
        let before = counter.value
        var busy = liveActivityOffered()
        busy.device?.relayState = .rebindNeeded
        store.noteRegistrationAnswer(busy.device)
        await Task.yield()
        await Task.yield()
        #expect(counter.value == before, "neither the consent nor a binding goes inside the pause")
        clockBox.now = clockBox.now.addingTimeInterval(61)
        await store.apply(busy)
        let body = fields(store)
        #expect(body.relayBinding != nil)
        #expect(body.liveActivityConsent != nil, "the consent rides the fresh binding")
    }
}

// MARK: - Pure rules

@Suite("Relay contract 1.49.0: rules of package D")
@MainActor
struct RelayContract149RulesTests {
    private let now = Date(timeIntervalSince1970: 1_795_000_000)

    @Test("the rebind policy: one, five and thirty minutes after the last binding, three a day")
    func rebindPolicy() {
        #expect(RelayRebindPolicy.next(attempts: [], lastBindingAt: nil, now: now) == .bindNow)
        #expect(RelayRebindPolicy.next(attempts: [], lastBindingAt: now, now: now) == .wait(until: now.addingTimeInterval(60)))
        #expect(RelayRebindPolicy.next(attempts: [], lastBindingAt: now.addingTimeInterval(-60), now: now) == .bindNow)
        let one = [now.addingTimeInterval(-10)]
        #expect(RelayRebindPolicy.next(attempts: one, lastBindingAt: one[0], now: now) == .wait(until: one[0].addingTimeInterval(300)))
        let two = [now.addingTimeInterval(-4000), now.addingTimeInterval(-1800)]
        #expect(RelayRebindPolicy.next(attempts: two, lastBindingAt: two[1], now: now) == .bindNow)
        let three = two + [now.addingTimeInterval(-1)]
        #expect(RelayRebindPolicy.next(attempts: three, lastBindingAt: three[2], now: now.addingTimeInterval(7200)) == .askPerson)
        // An attempt older than a day no longer counts.
        let old = [now.addingTimeInterval(-90000), now.addingTimeInterval(-1800), now.addingTimeInterval(-1700)]
        #expect(RelayRebindPolicy.next(attempts: old, lastBindingAt: old[2], now: now) == .wait(until: old[2].addingTimeInterval(1800)))
        // A clock that jumped back never blocks.
        #expect(RelayRebindPolicy.next(attempts: [], lastBindingAt: now.addingTimeInterval(500), now: now) == .bindNow)
    }

    private func me(relay: [String: Any]) -> [String: Any] {
        var block: [String: Any] = [
            "available": true,
            "offered": true,
            "state": "degraded",
            "instanceId": "6f1c2a4e-1b9d-4c3e-8a7f-0d2b5e9c1a37",
            "senderKeys": [Data(repeating: 7, count: 32).relayBase64URL],
            "envelopeVersions": [1],
            "consentTextVersion": "2026-11-22"
        ]
        block.merge(relay) { _, new in new }
        return ["push": ["relay": block]]
    }

    @Test("push.relay: operatorDecision and canDecide only behind their features key; reason always")
    func capabilityParse() {
        let body = me(relay: ["operatorDecision": "undecided", "canDecide": true, "reason": "relay_maintenance"])
        let closed = RelayCapability.parse(me: body, readsOperatorDecision: false)
        #expect(closed.operatorDecision == nil)
        #expect(!closed.canDecide)
        #expect(closed.isUsable, "without the key the offer alone decides, as before")
        #expect(closed.reason == "relay_maintenance")
        let open = RelayCapability.parse(me: body, readsOperatorDecision: true)
        #expect(open.operatorDecision == .undecided)
        #expect(open.canDecide)
        #expect(open.asksOperator)
        #expect(!open.isUsable)
        let on = RelayCapability.parse(me: me(relay: ["operatorDecision": "on", "canDecide": true]), readsOperatorDecision: true)
        #expect(on.isUsable)
        #expect(!on.asksOperator)
        #expect(on.reason == nil)
        // An unknown value is "not said", never a refusal.
        let odd = RelayCapability.parse(me: me(relay: ["operatorDecision": "later"]), readsOperatorDecision: true)
        #expect(odd.operatorDecision == nil)
        #expect(odd.isUsable)
    }

    @Test("the features key is read from the stored list")
    func operatorDecisionKey() throws {
        let defaults = try #require(UserDefaults(suiteName: "relay149.keys.\(UUID().uuidString)"))
        #expect(!ServerFeatureKeys.isOpen(.relayOperatorDecision, defaults: defaults))
        ServerFeatureKeys.record(["push.relay-operator-decision", "push.device-diagnostics", "x.unknown"], defaults: defaults)
        #expect(ServerFeatureKeys.isOpen(.relayOperatorDecision, defaults: defaults))
        #expect(ServerFeatureKeys.isOpen(.deviceDiagnostics, defaults: defaults))
        #expect(!ServerFeatureKeys.isOpen(.dayDoseOffset, defaults: defaults))
    }

    // MARK: localRunwayUntil

    @Test(
        "localRunwayUntil: the plan's reach for a client device, capped at the server's bound; null for every other decision; nothing while undecided"
    )
    func localRunway() {
        let bound = now.addingTimeInterval(DeviceLocalRunway.maximumAhead)
        #expect(DeviceLocalRunway.value(report: nil, coverageEnd: nil, now: now) == nil)
        #expect(DeviceLocalRunway.value(report: .delivery(.server), coverageEnd: now, now: now) == .some(nil))
        #expect(DeviceLocalRunway.value(report: DeviceMedicationDeliveryReport.none, coverageEnd: nil, now: now) == .some(nil))
        #expect(DeviceLocalRunway.value(report: .delivery(.client), coverageEnd: nil, now: now) == .some(bound))
        let eight = now.addingTimeInterval(8 * 86400)
        #expect(DeviceLocalRunway.value(report: .delivery(.client), coverageEnd: eight, now: now) == .some(eight))
        let far = now.addingTimeInterval(40 * 86400)
        #expect(DeviceLocalRunway.value(report: .delivery(.client), coverageEnd: far, now: now) == .some(bound))
        #expect(DeviceLocalRunway.maximumAhead < 14 * 86400, "the server refuses more than 14 days ahead")
        let past = now.addingTimeInterval(-3600)
        #expect(DeviceLocalRunway.value(report: .delivery(.client), coverageEnd: past, now: now) == .some(now))
    }

    private func encoded(_ fields: DeviceRegistrationPushFields) throws -> [String: Any] {
        struct Wrapper: Encodable {
            let fields: DeviceRegistrationPushFields
            func encode(to encoder: any Encoder) throws {
                try fields.encode(into: encoder)
            }
        }
        return try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(Wrapper(fields: fields))) as? [String: Any])
    }

    @Test("localRunwayUntil on the wire: an ISO instant, an explicit null, or absent; the fingerprint counts it by the day")
    func localRunwayEncoding() throws {
        var fields = DeviceRegistrationPushFields(medicationDelivery: .delivery(.client))
        let without = fields.fingerprint
        #expect(try encoded(fields)["localRunwayUntil"] == nil)
        fields.localRunwayUntil = .some(Date(timeIntervalSince1970: 1_795_000_000))
        let json = try encoded(fields)
        #expect(json["localRunwayUntil"] as? String == "2026-11-18T11:06:40Z")
        #expect(fields.fingerprint != without)
        var later = fields
        later.localRunwayUntil = .some(Date(timeIntervalSince1970: 1_795_000_000 + 600))
        #expect(later.fingerprint == fields.fingerprint, "the same day: every foreground would post otherwise")
        later.localRunwayUntil = .some(Date(timeIntervalSince1970: 1_795_000_000 + 2 * 86400))
        #expect(later.fingerprint != fields.fingerprint)
        fields.localRunwayUntil = .some(nil)
        let cleared = try encoded(fields)
        #expect(cleared.keys.contains("localRunwayUntil"))
        #expect(cleared["localRunwayUntil"] is NSNull)
        #expect(fields.fingerprint != without)
        #expect(!DeviceRegistrationPushFields(medicationDelivery: nil).fingerprint.contains("lr="))
    }

    @Test("the daily binding limit is told apart from the route's ordinary limiter by its wait")
    func dailyLimitHeuristic() {
        #expect(NotificationService.isRelayDailyLimit(retryAfter: nil))
        #expect(NotificationService.isRelayDailyLimit(retryAfter: 6 * 3600))
        #expect(!NotificationService.isRelayDailyLimit(retryAfter: 30))
    }

    // MARK: Server diagnostics

    @Test("push-diagnostics: the contract's shape decodes, with the parts the screen shows")
    func diagnosticsDecode() throws {
        let json = """
        {"deviceId":"d1","transport":"relay","sealed":true,
         "apnsToken":{"prefix":"0f0f0f0f","suffix":"0f0f0f0f"},"apnsEnvironment":"production",
         "relay":{"state":"degraded","since":"2026-11-22T10:00:00.000Z","reason":"relay_paused"},
         "binding":{"state":"bound","consent":true,"boundAt":"2026-11-22T09:00:00.000Z"},
         "budget":{"windowMinutes":60,"limit":6,"wakeLimit":4,"usedInWindow":2,"wakesUsedInWindow":1,"owedSyncs":0,"owedSince":null,"nextFreeAt":null},
         "medicationReminder":{"delivery":"client","localUntil":"2026-11-28T08:00:00.000Z"},
         "lastDelivery":{"alert":{"at":"2026-11-22T10:01:00.000Z","eventType":"MEDICATION_REMINDER","outcome":"pending","reason":"relay_paused"},
                         "silentSync":null,"wake":null,"liveActivity":null},
         "receipt":null,"serverTime":"2026-11-22T10:02:00.000Z"}
        """
        let diagnostics = try JSONDecoder().decode(PushServerDiagnostics.self, from: Data(json.utf8))
        #expect(diagnostics.transport == "relay")
        #expect(diagnostics.medicationReminder?.remindsLocally == true)
        #expect(diagnostics.medicationReminder?.localUntilDate == ISO8601DateFormatter().date(from: "2026-11-28T08:00:00Z"))
        #expect(diagnostics.budget?.usedInWindow == 2)
        #expect(diagnostics.budget?.limit == 6)
        #expect(diagnostics.lastDelivery?.alert?.verdict == .waiting(on: "relay_paused"))
        #expect(diagnostics.relayProblem == .paused)
    }

    @Test("push-diagnostics: the server's own key has no cap, a missing part is no error, an unknown reason is a generic problem")
    func diagnosticsTolerant() throws {
        let json = #"{"transport":"direct","budget":{"limit":null,"usedInWindow":3},"#
            + #""medicationReminder":{"delivery":"server","localUntil":null},"#
            + #""lastDelivery":{"alert":{"outcome":"dropped","reason":"deadline"}}}"#
        let diagnostics = try JSONDecoder().decode(PushServerDiagnostics.self, from: Data(json.utf8))
        #expect(diagnostics.budget?.limit == nil)
        #expect(diagnostics.medicationReminder?.remindsLocally == false)
        #expect(diagnostics.lastDelivery?.alert?.verdict == .notDelivered)
        #expect(diagnostics.relayProblem == nil)
        #expect(PushServerDiagnostics.relayProblem(reason: "relay_maintenance") == .maintenance)
        #expect(PushServerDiagnostics.relayProblem(reason: "something_new") == .other)
        #expect(PushServerDiagnostics.relayProblem(reason: "") == nil)
        for outcome in ["accepted", "opened", "sent"] {
            #expect(PushServerDiagnostics.Delivery(outcome: outcome, reason: nil).verdict == .delivered)
        }
        #expect(PushServerDiagnostics.Delivery(outcome: "pending", reason: nil).verdict == .waiting(on: nil))
        #expect(PushServerDiagnostics.Delivery(outcome: "skipped", reason: nil).verdict == .skipped)
        #expect(try JSONDecoder().decode(PushServerDiagnostics.self, from: Data("{}".utf8)).medicationReminder == nil)
    }

    @Test("the admin page is the server's /admin")
    func adminPage() {
        #expect(PushRelayAdminPage.url(server: URL(string: "https://health.example.org"))?
            .absoluteString == "https://health.example.org/admin")
        #expect(PushRelayAdminPage.url(server: nil) == nil)
    }

    // MARK: Inherited sign-in

    @Test("the inherited sign-in: the revoke request names the old server, the token and the device id")
    func inheritedSessionRequest() throws {
        let keychain = InMemoryKeychain()
        #expect(InheritedSession(keychain: keychain) == nil)
        try keychain.setString("https://old.example.org", forKey: KeychainKey.serverURL)
        #expect(InheritedSession(keychain: keychain) == nil, "no refresh token: nothing to revoke")
        try keychain.setString("refresh-1", forKey: KeychainKey.refreshToken)
        try keychain.setString("device-1", forKey: KeychainKey.deviceID)
        let session = try #require(InheritedSession(keychain: keychain))
        let request = try #require(session.revokeRequest())
        #expect(request.url?.absoluteString == "https://old.example.org/api/auth/refresh")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "X-Device-Id") == "device-1")
        let httpBody = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: httpBody) as? [String: Any])
        #expect(body["refreshToken"] as? String == "refresh-1")
        #expect(body["revoke"] as? Bool == true)
        try keychain.setString("http://old.example.org", forKey: KeychainKey.serverURL)
        #expect(InheritedSession(keychain: keychain) == nil, "never over plain http")
    }
}
