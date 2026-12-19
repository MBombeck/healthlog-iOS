import Foundation

// **#223 — the relay heals itself.**
//
// The person turned the relay on once. Three things lost it on the server
// while the app still wanted it, and each waited for a tap that nobody knew
// was owed:
//
// - A sign-out (a device row removed on the web, an expired session) turns
//   the relay off and revokes it. The next sign-in of the same account read
//   "answered" and asked nothing, and "on" was gone: no consent went again.
// - A device set up from a backup carries "on" without the binding key. The
//   app took the "on" back and waited for the question to be answered.
// - The server lost the binding of a device that is on (`relayState: none`
//   without a binding on its way): the app offered "Connect again" only.
//
// Now each one binds again without asking, with this device's own key:
// once per sign-in for the first, once per restore for the second, and under
// ``RelayRebindPolicy`` (paused, at most three a day) for the third. A
// relay the person turned off, or the operator, the device limit or the
// relay's block turned off, stays off. A consent text that changed since the
// person accepted is never accepted for them: the question comes instead.

extension PushRelayStore {
    /// How often a background wake or a silent push may read `/me` to heal.
    static let healCheckSpacing: TimeInterval = 15 * 60

    /// The relay was on when the account signed out: the next sign-in of the
    /// same account turns it on again. Kept per account, cleared by any other
    /// way off.
    var resumeOwed: Bool {
        defaults.bool(forKey: key("resumeAfterSignIn"))
    }

    /// Called by ``turnOff(reason:)`` before the local state goes.
    func noteTurnedOff(reason: OffReason) {
        if reason == .signOut {
            defaults.set(true, forKey: key("resumeAfterSignIn"))
            defaults.set(liveActivityUpdatesOn, forKey: key("resumeLiveActivity"))
        } else {
            defaults.removeObject(forKey: key("resumeAfterSignIn"))
            defaults.removeObject(forKey: key("resumeLiveActivity"))
        }
    }

    /// After a sign-in: the relay was on before the sign-out, the server
    /// offers it, and the consent text is the one the person accepted. Turns
    /// it on once, without asking. `true` when it did (the caller stops, the
    /// turn-on read `/me` itself).
    func resumeAfterSignInIfOwed(_ next: RelayCapability) async -> Bool {
        guard !isOn, resumeOwed, next.isUsable else { return false }
        let liveActivity = defaults.bool(forKey: key("resumeLiveActivity"))
        // One try per sign-in: whatever happens next, no loop.
        defaults.removeObject(forKey: key("resumeAfterSignIn"))
        defaults.removeObject(forKey: key("resumeLiveActivity"))
        guard let accepted = defaults.string(forKey: key("consentVersion")), accepted == next.consentTextVersion else {
            // The text changed: the person reads it first.
            markNeverAnswered()
            defaults.removeObject(forKey: key("answered"))
            return false
        }
        HLLog.notifications.notice("push relay: on again after the sign-in")
        await turnOn(liveActivityUpdates: liveActivity)
        return true
    }

    /// "On" restored from a backup, without this device's binding key, under
    /// the consent text the person accepted: bound again with a key made
    /// here. `false` when the text changed (the caller asks then).
    func resumeRestoredConsent(_ next: RelayCapability) -> Bool {
        guard let accepted = acceptedConsentVersion, accepted == next.consentTextVersion, next.isUsable,
              (try? keyring.ensureBindingKey(host: client.host)) != nil else { return false }
        HLLog.notifications.notice("push relay: restored on, bound again with this device's key")
        // The push-to-start token on disk may be the other device's.
        pushToStartToken = currentPushToStartToken?()
        if liveActivityUpdatesOn { liveActivityConsentDue = true }
        bindingDue = true
        bindingRequest += 1
        needsReconnect = false
        return true
    }

    /// The relay is on and the server holds no binding, and none is on its
    /// way: bind again under the policy. Returns whether to post now.
    func rebindLostBinding() -> Bool {
        guard !awaitingBinding, !bindingDue else {
            needsReconnect = false
            return false
        }
        return rebindIfDue()
    }

    /// A background wake or a silent push: read `/me` (``refresh()``, which
    /// heals what it finds) when the person wants the relay, at most every
    /// ``healCheckSpacing``. A binding that found no APNs token in this
    /// process asks the system for one.
    func healCheck() async {
        guard isOn || resumeOwed, accountKey() != nil else { return }
        let now = clock()
        let last = defaults.double(forKey: key("healCheckAt"))
        // A clock set back does not hold the check off.
        guard now.timeIntervalSince1970 - last >= Self.healCheckSpacing || last > now.timeIntervalSince1970 else { return }
        defaults.set(now.timeIntervalSince1970, forKey: key("healCheckAt"))
        await refresh()
        if bindingDue { await reRegisterFetchingToken?() }
    }
}
