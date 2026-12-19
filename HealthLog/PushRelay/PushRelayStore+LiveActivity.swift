import CryptoKit
import Foundation

// **#190 (17:58, 18:11, 18:29) — Live Activity start and update over the
// relay.**
//
// A separate consent, off by default: ActivityKit cannot decrypt, so the relay
// and Apple see when a dose is due. Only the device can switch it on
// (`hl-la-consent-v1`, signed with the binding key); it withdraws through the
// server (`hl-la-withdraw-v1`) and directly at the relay. The relay starts
// and updates only Activities of its own type (``HealthLogDoseAttributes``,
// `relayStart: true`); Activities the app started keep their direct path and
// the `end` of today.

extension PushRelayStore {
    /// The text version the consent is signed for.
    static let liveActivityConsentTextVersion = "2026-11-21"
    /// A push-to-start statement is valid for 30 days; it is signed again
    /// after 25.
    static let startStatementRefresh: TimeInterval = 25 * 24 * 60 * 60
    /// #241: a consent the server still reads as not taken is signed
    /// again no sooner than this after the last one went out, and only on a
    /// reading of `/me` or an answer, never in a loop.
    static let liveActivityConsentRetryPause: TimeInterval = 60 * 60
    /// Where the push-to-start token is kept. It belongs to the installation,
    /// not to an account, and it is no secret the Keychain would have to
    /// carry over a reinstall (iOS issues a new one then).
    static let pushToStartTokenKey = "hl.pushRelay.device.pushToStartToken"

    /// The push-to-start token of ``HealthLogDoseAttributes`` (hex), kept on
    /// disk: iOS reports it when it changes, not on every launch, so a
    /// process that only waited for the stream had none to send.
    var pushToStartToken: String? {
        get { defaults.string(forKey: Self.pushToStartTokenKey) }
        set { defaults.set(newValue, forKey: Self.pushToStartTokenKey) }
    }

    /// The server reports `push.live-activity-relay` and offers `start`.
    ///
    /// The features key lives in `UserDefaults`, which SwiftUI does not
    /// observe. `featureRevision` is the observed part: on the first pass
    /// after sign-in `/me` lands before `/api/version`, and a screen that read
    /// the gate in between kept its switch locked (device test 319).
    var liveActivityUpdatesOffered: Bool {
        _ = featureRevision
        return capability.isUsable && liveActivityFeature() && capability.liveActivity.contains("start")
    }

    /// `/api/version` recorded its `features`: screens read the gate again,
    /// and a waiting "Turn on" for Live Activity updates is granted.
    func serverFeaturesRecorded() async {
        featureRevision &+= 1
        if grantWantedLiveActivityUpdates() { await reRegister?() }
        // `/me` was read before the server named the operator-decision key
        // (first pass after sign-in): read it once more, now with the key.
        if ServerFeatureKeys.isOpen(.relayOperatorDecision), capability.available, capability.operatorDecision == nil {
            await refresh()
        }
    }

    /// "Turn on" asked for Live Activity updates as well: granted now when
    /// the gate is open, otherwise kept until it opens.
    func wantLiveActivityUpdates() {
        if liveActivityUpdatesAvailable {
            grantLiveActivityUpdates()
        } else {
            defaults.set(true, forKey: key("liveActivityWanted"))
        }
    }

    /// Grants the waiting wish once the gate is open. `true` when it did, so
    /// the caller sends the consent.
    @discardableResult
    func grantWantedLiveActivityUpdates() -> Bool {
        guard defaults.bool(forKey: key("liveActivityWanted")), isOn else { return false }
        guard liveActivityUpdatesAvailable else { return false }
        defaults.removeObject(forKey: key("liveActivityWanted"))
        guard !liveActivityUpdatesOn else { return false }
        grantLiveActivityUpdates()
        return true
    }

    /// The second switch can be used: offered, and the relay is on.
    var liveActivityUpdatesAvailable: Bool {
        isOn && liveActivityUpdatesOffered
    }

    /// The second switch.
    func setLiveActivityUpdates(_ on: Bool) async {
        if on {
            guard liveActivityUpdatesAvailable, !liveActivityUpdatesOn else { return }
            grantLiveActivityUpdates()
        } else {
            defaults.removeObject(forKey: key("liveActivityWanted"))
            // The person's own no: the question does not come after it.
            closeLiveActivityQuestion()
            guard liveActivityUpdatesOn else { return }
            setLiveActivityFlag(false)
            liveActivityConsentDue = false
            liveActivityWithdrawDue = true
            await revokeLiveActivityAtRelay()
            await onLiveActivityConsentWithdrawn?()
        }
        await reRegister?()
    }

    func grantLiveActivityUpdates() {
        setLiveActivityFlag(true)
        liveActivityConsentDue = true
        liveActivityWithdrawDue = false
    }

    private func setLiveActivityFlag(_ on: Bool) {
        liveActivityUpdatesOn = on
        defaults.set(on, forKey: key("liveActivityUpdates"))
    }

    /// The relay went off: the server drops the Live Activity consent and the
    /// push-to-start token with it; nothing more to send.
    func clearLiveActivityLocally() {
        setLiveActivityFlag(false)
        defaults.removeObject(forKey: key("liveActivityWanted"))
        liveActivityConsentDue = false
        liveActivityConsentSentAt = nil
        liveActivityWithdrawDue = false
        relayStartedActivityTokens = []
        relayStartedActivityDoses = [:]
        relayStartedActivityStartIds = [:]
        relayActivityProofsSentAt = nil
        activityReport.taken = [:]
        defaults.removeObject(forKey: key("laStartToken"))
        defaults.removeObject(forKey: key("laStartIat"))
    }

    /// `statement_stale`: sign the Live Activity statements again next time.
    func liveActivityStatementsStale() {
        liveActivityConsentDue = liveActivityUpdatesOn
        defaults.removeObject(forKey: key("laStartIat"))
    }

    /// Withdraw at the relay directly; works with the server down.
    private func revokeLiveActivityAtRelay() async {
        guard let binding = keyring.state()?.binding, let token = keyring.bindingToken(),
              let key = keyring.bindingKey() else { return }
        _ = await client.revokeLiveActivity(apnsToken: token, instanceId: binding.instanceId, bindingKey: key)
    }

    /// After a `/me` reading: the started dose for the name, a waiting wish
    /// for Live Activity updates granted, and the consent sent again while
    /// the relay has not accepted it. `true` when a registration should go
    /// out now: the wish was granted, or the consent is due and the device
    /// is bound (contract 1.3: the consent counts only while bound).
    @discardableResult
    func noteLiveActivityState(_ next: RelayCapability) -> Bool {
        onLiveActivityStarted?(next.device?.liveActivityStarted)
        let granted = grantWantedLiveActivityUpdates()
        // This reading's registration is the one resend; its answer starts
        // no second one (``liveActivityConsentSentAt``).
        let owed = consentIsOwed(to: next.device)
        // #196: the server said it holds no usable start token.
        let startOwed = startTokenOwed(to: next.device)
        return owed || granted || startOwed
    }

    /// The person consented, the relay has not taken it: the consent is due
    /// again, signed fresh with the current binding key. `true` when it goes
    /// now.
    ///
    /// #241: the relay keeps the consent per binding, and the server
    /// never replays one (`iat` holds 300 s). After a rebind it reads
    /// `liveActivityConsent: false` until the device signs again. Only while
    /// bound: a device that is not bound gets the consent with its next
    /// binding (``addLiveActivityFields(to:apnsToken:instanceId:)``). Not
    /// within ``liveActivityConsentRetryPause`` of the last one sent, so a
    /// server that keeps reading `false` gets one attempt per pause. The
    /// switch is never changed here: `false` is the relay's state, not the
    /// person's no. While the server's switch is off it simply sends nothing.
    private func consentIsOwed(to device: RelayCapability.Device?) -> Bool {
        guard liveActivityUpdatesOn, liveActivityUpdatesOffered, let device, !device.liveActivityConsent,
              device.relayState == .bound else { return false }
        if let sentAt = liveActivityConsentSentAt,
           clock().timeIntervalSince(sentAt) < Self.liveActivityConsentRetryPause { return false }
        liveActivityConsentDue = true
        return true
    }

    /// The `push` block of a `POST /api/devices` answer: the same device
    /// state as `/me`, read at once, so the started dose's name does not wait
    /// for the next foreground (#190, 20:09).
    func noteRegistrationAnswer(_ device: RelayCapability.Device?) {
        guard let device else { return }
        var next = capability
        next.device = device
        capability = next
        // D1 (8): the answer's `envelope` switches the mode at once, not
        // only with the next `/me`.
        updateEnvelopeMode(seals: next.seals, device: device)
        onLiveActivityStarted?(device.liveActivityStarted)
        guard isOn else {
            // #223: the first registration after a sign-in heals too.
            if resumeOwed, !device.consent { Task { _ = await resumeAfterSignInIfOwed(next) } }
            return
        }
        var postNeeded = false
        // Contract 1.2: `rebind_needed` right after a bind attempt is a busy
        // relay. The next attempt is planned from here, not from the next
        // foreground.
        if device.relayState == .rebindNeeded {
            awaitingBinding = false
            postNeeded = rebindIfDue()
        } else if device.relayState == .none, device.reportsRelayState {
            // #223: the server lost the binding; one on its way (this
            // body's) is read by the next `/me`, not here.
            postNeeded = rebindLostBinding()
        }
        // Contract 1.3, #241: bound, but the relay holds no consent. It
        // goes again with a fresh `iat` unless one went out within the pause
        // (``consentIsOwed(to:)``), so the answer to that very body starts
        // no second one.
        if consentIsOwed(to: device) { postNeeded = true }
        // After the registration that carried this answer has been recorded.
        if postNeeded { Task { await reRegister?() } }
    }

    /// The push-to-start token changed (``HealthLogDoseAttributes``).
    func notePushToStartToken(_ tokenHex: String?) async {
        guard pushToStartToken != tokenHex else { return }
        pushToStartToken = tokenHex
        if liveActivityUpdatesOn { await reRegister?() }
    }

    /// The update tokens of the Activities the relay started, each with its
    /// dose once the server named it and its start id when it has one
    /// (#196). The list is the full current set: an Activity that ended on
    /// the device is no longer in it, and the next registration drops its
    /// token on the server (contract 1.6).
    func noteRelayStartedActivityTokens(
        _ tokens: [String],
        doses: [String: RelayCapability.Device.StartedDose] = [:],
        startIds: [String: String] = [:]
    ) async {
        let sorted = tokens.sorted()
        let named = doses.filter { sorted.contains($0.key) }
        let ids = startIds.filter { sorted.contains($0.key) }
        guard relayStartedActivityTokens != sorted || relayStartedActivityDoses != named
            || relayStartedActivityStartIds != ids else { return }
        relayStartedActivityTokens = sorted
        relayStartedActivityDoses = named
        relayStartedActivityStartIds = ids
        if sorted.isEmpty { relayActivityProofsSentAt = nil }
        if liveActivityUpdatesOn { await reRegister?() }
    }

    /// **`hl-activity-v1` ages.** A relay update or end needs a statement
    /// younger than 12 hours less 5 minutes. While an Activity of the relay
    /// runs, the registration goes out again once the statements the server
    /// holds are eleven hours old; the entry's dedup part has changed by
    /// then (``RelayStartedActivityToken/fingerprintPart``). `true` when a
    /// registration was asked for.
    @discardableResult
    func refreshRelayActivityProofsIfDue() async -> Bool {
        guard liveActivityUpdatesOn, !relayStartedActivityTokens.isEmpty, let sentAt = relayActivityProofsSentAt,
              clock().timeIntervalSince(sentAt) >= RelayStartedActivityToken.proofRefresh else { return false }
        await reRegister?()
        return true
    }

    /// The Live Activity part of `POST /api/devices`.
    func addLiveActivityFields(to fields: inout DeviceRegistrationPushFields, apnsToken: Data, instanceId: String) {
        guard let bindingKey = keyring.bindingKey() else { return }
        let host = client.host
        let tokenTag = RelayEnvelope.tokenTag(of: apnsToken)
        let iat = Int64(clock().timeIntervalSince1970)
        if liveActivityWithdrawDue {
            let text = RelayStatement.liveActivityWithdraw(host: host, instanceId: instanceId, tokenTag: tokenTag, iat: iat)
            if let signature = try? RelayStatement.sign(text, with: bindingKey) {
                fields.liveActivityWithdraw = RelayLiveActivityWithdraw(iat: iat, signature: signature.relayBase64URL)
            }
        }
        guard liveActivityUpdatesOn else {
            if defaults.string(forKey: key("laStartToken")) != nil {
                fields.liveActivityStart = .some(nil)
            }
            return
        }
        // #241: a new binding is a new record at the relay without a
        // consent; the server binds first and passes the consent on right
        // after, so it always rides the same body.
        let rebinding = fields.relayBinding != nil && liveActivityUpdatesOffered
        if liveActivityConsentDue || rebinding {
            let version = capability.liveActivityConsentTextVersion ?? Self.liveActivityConsentTextVersion
            let text = RelayStatement.liveActivityConsent(
                host: host,
                instanceId: instanceId,
                tokenTag: tokenTag,
                textVersion: version,
                iat: iat
            )
            if let signature = try? RelayStatement.sign(text, with: bindingKey) {
                fields.liveActivityConsent = RelayLiveActivityConsent(textVersion: version, iat: iat, signature: signature.relayBase64URL)
            }
        }
        // A binding or a consent in this body means the server's row or the
        // relay's record is new: the start token goes with it.
        let renewed = fields.relayBinding != nil || fields.liveActivityConsent != nil
        if let start = startIfDue(apnsTokenTag: tokenTag, instanceId: instanceId, bindingKey: bindingKey, iat: iat, renewed: renewed) {
            fields.liveActivityStart = .some(start)
        }
        fields.relayStartedActivities = relayStartedActivityTokens.map {
            let dose = relayStartedActivityDoses[$0]
            return RelayStartedActivityToken(
                token: $0,
                medicationId: dose?.medicationId,
                slotInstant: dose?.slotInstant,
                startId: relayStartedActivityStartIds[$0],
                proof: activityProof(liveActivityTokenHex: $0)
            )
        }
    }

    /// **R1 (4).** The server took a body with these Live Activity parts:
    /// the withdrawal and the consent are no longer due, and the start
    /// statement counts as sent (or withdrawn) only now.
    func acceptLiveActivityFields(_ fields: DeviceRegistrationPushFields) {
        noteRelayActivitiesTaken(fields)
        if let iat = fields.relayStartedActivities.compactMap(\.proof?.statement.iat).min() {
            relayActivityProofsSentAt = Date(timeIntervalSince1970: TimeInterval(iat))
        }
        if fields.liveActivityWithdraw != nil { liveActivityWithdrawDue = false }
        if fields.liveActivityConsent != nil, liveActivityUpdatesOn {
            liveActivityConsentDue = false
            liveActivityConsentSentAt = clock()
        }
        switch fields.liveActivityStart {
        case .some(.none):
            defaults.removeObject(forKey: key("laStartToken"))
            defaults.removeObject(forKey: key("laStartIat"))
        case let .some(.some(start)):
            startTokenSentThisLaunch = true
            startResendGranted = false
            // The same token sent once more although the server says it
            // holds none: that was the day's resend of this token, whichever
            // path it took. A new token's first send is not a resend.
            if serverLacksStartToken, defaults.string(forKey: key("laStartToken")) == start.token {
                startResendBrake.note(token: start.token, now: clock())
            }
            defaults.set(start.token, forKey: key("laStartToken"))
            defaults.set(NSNumber(value: start.statement.iat), forKey: key("laStartIat"))
        case .none:
            break
        }
    }

    /// #196 (`push.live-activity-token-state`): the server said it holds
    /// a push-to-start token the relay still takes. Then an unchanged token
    /// does not go again with the launch's first registration. Without the
    /// key, or when the block does not say, nothing is assumed.
    var serverHoldsStartToken: Bool {
        liveActivityTokenStateFeature() && capability.device?.liveActivityStartTokenHeld == true
    }

    /// The server's "no" on the start token, behind
    /// `push.live-activity-token-state`.
    var serverLacksStartToken: Bool {
        liveActivityTokenStateFeature() && capability.device?.liveActivityStartTokenHeld == false
    }

    var startResendBrake: LiveActivityResendBrake {
        LiveActivityResendBrake(defaults: defaults, key: key("laStartResend"))
    }

    /// A `/me` reading said the server holds no usable push-to-start token
    /// (behind `push.live-activity-token-state`): the start token goes again
    /// with the next registration, even when it went this launch. `true`
    /// when a registration should go out.
    ///
    /// At most once per token and day (``LiveActivityResendBrake``): a server
    /// that says "no" on every reading asked for a registration on every
    /// foreground. The registration answer starts no second one either.
    func startTokenOwed(to device: RelayCapability.Device?) -> Bool {
        guard liveActivityTokenStateFeature(), liveActivityUpdatesOn, let token = pushToStartToken,
              device?.liveActivityStartTokenHeld == false else { return false }
        guard startResendBrake.take(token: token, now: clock()) else { return false }
        startResendGranted = true
        startTokenSentThisLaunch = false
        return true
    }

    /// The day's resend of this token went out and the server still says
    /// "no": the launch's first registration does not carry it again.
    private func startResendSpent(_ tokenHex: String) -> Bool {
        serverLacksStartToken && !startResendGranted && startResendBrake.isSpent(token: tokenHex, now: clock())
    }

    /// A `/me` reading said the server lacks the direct path's token
    /// (`liveActivityPushToken: false`, behind the same key).
    func liveActivityPushTokenMissing(on device: RelayCapability.Device?) -> Bool {
        liveActivityTokenStateFeature() && device?.liveActivityPushTokenHeld == false
    }

    /// The server's word on the direct path's token for the registration:
    /// `nil` without `push.live-activity-token-state` or when it did not say.
    var serverHoldsLiveActivityPushToken: Bool? {
        guard liveActivityTokenStateFeature() else { return nil }
        return capability.device?.liveActivityPushTokenHeld
    }

    /// `hl-la-start-v1` when the push-to-start token is new, its statement
    /// is older than ``startStatementRefresh``, the server has not taken it
    /// in this launch yet, or the body renews the binding or the consent. A
    /// server that says it holds none gets the same token once a day
    /// (``startResendSpent(_:)``).
    private func startIfDue(
        apnsTokenTag: Data,
        instanceId: String,
        bindingKey: Curve25519.Signing.PrivateKey,
        iat: Int64,
        renewed: Bool
    ) -> RelayLiveActivityStart? {
        guard let tokenHex = pushToStartToken, let startToken = Data(relayHex: tokenHex) else { return nil }
        let sentToken = defaults.string(forKey: key("laStartToken"))
        let sentIat = defaults.object(forKey: key("laStartIat")) as? Int64 ?? (defaults.object(forKey: key("laStartIat")) as? NSNumber)?
            .int64Value
        if sentToken == tokenHex, let sentIat, TimeInterval(iat - sentIat) < Self.startStatementRefresh,
           startTokenSentThisLaunch || serverHoldsStartToken || startResendSpent(tokenHex), !renewed { return nil }
        let startTag = RelayEnvelope.tokenTag(of: startToken)
        let text = RelayStatement.liveActivityStart(
            host: client.host,
            instanceId: instanceId,
            tokenTag: apnsTokenTag,
            startTokenTag: startTag,
            iat: iat
        )
        guard let signature = try? RelayStatement.sign(text, with: bindingKey) else { return nil }
        return RelayLiveActivityStart(
            token: tokenHex,
            statement: .init(instanceId: instanceId, tokenTag: apnsTokenTag.relayHex, laTokenTag: startTag.relayHex, iat: iat),
            signature: signature.relayBase64URL
        )
    }
}
