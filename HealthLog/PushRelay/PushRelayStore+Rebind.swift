import Foundation

// **Contract 1.49.0, part 1 (1.2, 1.3, 1.7): what the device does about the
// state the server reports.** A `rebind_needed` is bound again without the
// person, with pauses and a daily cap; an answered challenge posts a fresh
// binding at once; the daily limit of new bindings pauses them for a day; a
// new consent text asks again; an admin is pointed to the web once.

/// When a `rebind_needed` is answered with a fresh binding.
///
/// The person consented to the relay already, so the retry is not a new
/// decision. It is spaced (a busy relay needs a moment) and capped, because
/// the server allows ten new bindings per account in 24 hours. After the cap
/// the person is asked to connect again.
enum RelayRebindPolicy {
    /// The pause after the last binding before the first, second and third
    /// automatic one.
    static let pauses: [TimeInterval] = [60, 5 * 60, 30 * 60]
    static let window: TimeInterval = 24 * 60 * 60

    enum Step: Equatable {
        case bindNow
        case wait(until: Date)
        case askPerson
    }

    /// - Parameters:
    ///   - attempts: the automatic bindings already made.
    ///   - lastBindingAt: when the server last took a binding of any kind.
    static func next(attempts: [Date], lastBindingAt: Date?, now: Date) -> Step {
        let recent = attempts.filter { $0 <= now && now.timeIntervalSince($0) < window }
        guard recent.count < pauses.count else { return .askPerson }
        guard let lastBindingAt, lastBindingAt <= now else { return .bindNow }
        let due = lastBindingAt.addingTimeInterval(pauses[recent.count])
        return due <= now ? .bindNow : .wait(until: due)
    }
}

// MARK: - Binding again

extension PushRelayStore {
    private var rebindAttempts: [Date] {
        (defaults.array(forKey: key("rebindAttempts")) as? [Double] ?? []).map(Date.init(timeIntervalSince1970:))
    }

    private var lastBindingAt: Date? {
        let stamp = defaults.double(forKey: key("lastBindingAt"))
        return stamp > 0 ? Date(timeIntervalSince1970: stamp) : nil
    }

    /// The server took a body with a binding.
    func noteBindingSent() {
        defaults.set(clock().timeIntervalSince1970, forKey: key("lastBindingAt"))
    }

    /// `429 devices.push.relay_daily_limit` holds until this instant.
    var bindingPaused: Bool {
        let until = defaults.double(forKey: key("bindPausedUntil"))
        return until > clock().timeIntervalSince1970
    }

    /// The two refusals of `POST /api/devices` that are not about a push
    /// field (contract 1.3). `true` when `code` was one of them.
    func noteRegistrationRefusal(code: String) -> Bool {
        switch code {
        case "devices.register.signed_in_elsewhere":
            signedInElsewhere = true
        case "devices.push.relay_daily_limit":
            // Back off until the next day; the relay stays on.
            defaults.set(clock().addingTimeInterval(RelayRebindPolicy.window).timeIntervalSince1970, forKey: key("bindPausedUntil"))
        default:
            return false
        }
        return true
    }

    /// The server reports `rebind_needed` while the relay is on. Returns
    /// whether a registration should go out now.
    func rebindIfDue() -> Bool {
        guard !bindingPaused else {
            needsReconnect = false
            return false
        }
        // A binding is waiting already: it goes now.
        guard !bindingDue else {
            needsReconnect = false
            return true
        }
        let now = clock()
        switch RelayRebindPolicy.next(attempts: rebindAttempts, lastBindingAt: lastBindingAt, now: now) {
        case .bindNow:
            let kept = rebindAttempts.filter { now.timeIntervalSince($0) < RelayRebindPolicy.window } + [now]
            defaults.set(kept.map(\.timeIntervalSince1970), forKey: key("rebindAttempts"))
            bindingDue = true
            bindingRequest += 1
            needsReconnect = false
            return true
        case let .wait(until):
            needsReconnect = false
            planRebindCheck(after: until.timeIntervalSince(now))
            return false
        case .askPerson:
            needsReconnect = true
            return false
        }
    }

    private func planRebindCheck(after delay: TimeInterval) {
        if let scheduleRebindCheck {
            scheduleRebindCheck(delay)
            return
        }
        rebindCheck?.cancel()
        rebindCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(1, delay)))
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    /// The relay took this device's answer to a conflict challenge: a fresh
    /// binding goes to the server at once.
    func rebindAfterChallenge() async {
        guard isOn, !bindingPaused else { return }
        bindingDue = true
        bindingRequest += 1
        needsReconnect = false
        await reRegister?()
    }
}

// MARK: - A new consent text, and the admin's decision

extension PushRelayStore {
    /// "Keep on" under the changed text: the new version is what the person
    /// accepted, and the next registration says so. No new binding.
    func acceptConsentText() async {
        guard asksConsentAgain, let version = capability.consentTextVersion else { return }
        defaults.set(version, forKey: key("consentVersion"))
        acceptedConsentVersion = version
        await reRegister?()
    }

    /// An admin of a server whose relay decision is open, asked once on this
    /// device (contract 1.7). The decision itself is made on the web: the
    /// admin routes take a cookie only.
    var asksOperatorQuestion: Bool {
        capability.asksOperator && !operatorQuestionAnswered
    }

    func answerOperatorQuestion() {
        operatorQuestionAnswered = true
        defaults.set(true, forKey: key("operatorAsked"))
    }
}
