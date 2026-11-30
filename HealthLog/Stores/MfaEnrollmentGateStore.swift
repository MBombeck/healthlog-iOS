import Foundation
import Observation

/// Forced second-factor enrolment state (parity item 2.3).
///
/// Web ships `/enroll-mfa` (`src/app/enroll-mfa/page.tsx:22-64`) as an
/// interstitial the proxy redirects to whenever the operator mandates MFA and
/// the account has no active second factor. iOS had no counterpart at all, so on
/// such an instance the app was **unusable**: every surface worked, nothing told
/// the user why the operator expected a second factor, and there was no path to
/// enrol one. This store drives the equivalent modal gate.
///
/// **No persistence.** The requirement is server-derived and re-read on every
/// authentication tick, exactly like `DisclaimerAckStore`'s server path. Caching
/// it would let a lifted policy keep gating, or a newly-applied one stay
/// invisible.
@MainActor
@Observable
public final class MfaEnrollmentGateStore {
    /// `true` when the server says this account must enrol a second factor.
    public private(set) var isRequired: Bool = false
    /// The deadline while the grace period of a server 1.50 policy runs
    /// (`mfaEnrollment.state == "grace"`), `nil` otherwise. The dashboard
    /// shows its quiet notice from it; the gate never rises on it.
    public private(set) var graceDueAt: Date?
    /// Whether the first resolve has completed. The gate waits on this so it
    /// never flashes before the server answers.
    public private(set) var hasLoaded: Bool = false
    public private(set) var error: HLError?
    /// Server 1.50: the deadline that has passed, shown on the gate.
    public private(set) var requiredSinceDueAt: Date?
    /// The server refused a request of this session with `403
    /// auth.mfa.enrollment_required` (refresh or a route; server 1.51, not
    /// 1.50). Only then does the gate rise; it wins over every other gate,
    /// and the client holds its requests (`APIClient+MfaEnrollmentHold`).
    /// `/me` saying `required` alone never sets it: 1.50 keeps the token
    /// working and only refuses a new sign-in, so the app shows a notice.
    ///
    /// **A mirror, never a second truth.** The hold on the client is the one
    /// state; this is what the views observe of it. It is written in exactly
    /// one place, ``adoptHold()``, from the client's own answer. Whoever
    /// wants the gate down releases the hold and reads it back; nothing sets
    /// this to `false` beside a hold that still stands. A gate that fell
    /// while the hold stood left an open shell in which every request failed
    /// on the device, with no way to ask again.
    public private(set) var isEnforcedByServer: Bool = false
    /// A re-check is on the wire.
    public private(set) var isRechecking: Bool = false
    /// The last re-check the person asked for still found no factor.
    public private(set) var recheckFoundNoFactor: Bool = false

    private let repo: MfaEnrollmentRepository
    private let hold: MfaEnrollmentHoldControl

    public init(repo: MfaEnrollmentRepository, hold: MfaEnrollmentHoldControl = .none) {
        self.repo = repo
        self.hold = hold
    }

    /// Refresh from the server. **Fail-soft in the safe direction:** a network
    /// error leaves `isRequired` untouched and does NOT set `hasLoaded`, so a
    /// blip can never raise the gate on a healthy account. See
    /// `MfaEnrollmentRepository` for why fail-open is the correct bias here.
    ///
    /// What the answer does to the hold:
    /// - `none` / `grace`: the server names no duty, so the hold is released
    ///   and the gate follows it down. Were the answer wrong, the next `403`
    ///   raises both again.
    /// - `required`: nothing is released; the hold stands if it stood.
    /// - an unknown `state`: no answer. It lowers nothing and raises nothing.
    public func refresh() async {
        await read()
        await adoptHold()
    }

    /// One read of `/api/auth/me`, applied. It never touches
    /// ``isEnforcedByServer``; the caller reads the hold back afterwards.
    private func read() async {
        error = nil
        do {
            let reading = try await repo.fetchEnrollmentReading()
            // #199: the server's own list of open routes for the hold.
            await hold.adoptOpenPaths(reading.openPaths)
            switch reading.status {
            case .none, .grace:
                isRequired = false
                graceDueAt = reading.status.graceDueAt
                requiredSinceDueAt = nil
                await hold.release()
            case .required:
                isRequired = true
                graceDueAt = nil
                requiredSinceDueAt = reading.requiredSinceDueAt
            case .unknown:
                break
            }
            hasLoaded = true
        } catch let err as HLError {
            error = err
        } catch {
            self.error = .unknown(String(describing: error))
        }
    }

    public func clearError() {
        error = nil
    }

    /// Reads the client's hold back into the gate. The only writer of
    /// ``isEnforcedByServer``. A standing hold is a refusal the server gave
    /// this session, so the requirement is known and resolved with it.
    private func adoptHold() async {
        let held = await hold.isHeld()
        isEnforcedByServer = held
        guard held else { return }
        isRequired = true
        hasLoaded = true
        graceDueAt = nil
    }

    /// The client's hold changed (server 1.50: a request of this session was
    /// refused with `auth.mfa.enrollment_required`). The gate follows on the
    /// same tick; the token and every queued write stay where they are.
    public func syncWithHold() async {
        await adoptHold()
    }

    /// The one re-check after the person comes back: "Erneut prüfen", or the
    /// app in the foreground while the gate is up. One read of
    /// `/api/auth/me`, which stays open during the hold, so nothing else goes
    /// out meanwhile. Only when that read needed a refresh the hold held back
    /// (the access token has expired) is the hold lifted for a second read,
    /// which then renews the token through the same refresh token. Returns
    /// `true` when the gate came down.
    ///
    /// One at a time: a second call while one runs returns the current
    /// answer. A read that fails holds the requests again, so a failed
    /// re-check never turns into a stream of refusals. The gate is read back
    /// from the hold once, at the end, so it never flickers in between.
    @discardableResult
    public func recheck(userInitiated: Bool = false) async -> Bool {
        guard !isRechecking else { return !isEnforcedByServer }
        isRechecking = true
        defer { isRechecking = false }
        let wasHeld = await hold.isHeld()
        // The client shares one `/api/auth/me` answer for a few seconds; a
        // re-check must ask the server, not read the answer it came from.
        await hold.forgetAccountRead()
        await read()
        if error == .mfaEnrollmentRequired {
            await hold.release()
            await read()
            if error != nil, wasHeld {
                // No answer: the session is as held as it was.
                await hold.engage()
            }
        }
        await adoptHold()
        let lifted = !isEnforcedByServer
        if lifted {
            recheckFoundNoFactor = false
        } else if userInitiated {
            recheckFoundNoFactor = true
        }
        return lifted
    }

    /// Sign-out, account deletion, server switch. The hold is keyed by the
    /// session's credential and ends with it on its own; it is released here
    /// all the same, so gate and hold never part ways.
    public func clearOnLogout() {
        isRequired = false
        graceDueAt = nil
        requiredSinceDueAt = nil
        isEnforcedByServer = false
        isRechecking = false
        recheckFoundNoFactor = false
        // The next account on this device is asked for itself.
        UserDefaults.standard.removeObject(forKey: Self.graceDismissedDefaultsKey)
        hasLoaded = false
        error = nil
        Task { [hold] in await hold.release() }
    }

    /// Test-only seam — set the resolved state without a round-trip, mirroring
    /// `DisclaimerAckStore.seedForTesting`.
    func seedForTesting(isRequired: Bool, hasLoaded: Bool, graceDueAt: Date? = nil) {
        self.isRequired = isRequired
        self.hasLoaded = hasLoaded
        self.graceDueAt = graceDueAt
    }

    /// Whether the grace notice shows: a deadline still ahead, the gate down,
    /// and the person has not hidden the notice for this very deadline.
    public nonisolated static func showsGraceNotice(
        graceDueAt: Date?,
        isRequired: Bool,
        dismissedDueAt: String,
        now: Date = .now
    ) -> Bool {
        guard let graceDueAt, !isRequired, graceDueAt > now else { return false }
        return dismissedDueAt != graceDismissalToken(graceDueAt)
    }

    /// The value the dismissal stores: the deadline it was given for, so a new
    /// policy with a new deadline asks again.
    public nonisolated static func graceDismissalToken(_ dueAt: Date) -> String {
        String(Int(dueAt.timeIntervalSince1970))
    }

    /// `UserDefaults` key of the dismissal.
    public nonisolated static let graceDismissedDefaultsKey = "hl.mfaEnroll.graceDismissedDueAt"

    /// Pure gate decision, extracted `static` (the `DisclaimerAckStore
    /// .shouldGate` precedent) so the before-the-product gating contract is
    /// unit-testable without standing up the view tree.
    ///
    /// The gate shows iff the state is resolved and the server actually
    /// refused this session (`isEnforcedByServer`). `/me` saying `required`
    /// is not enough (server 1.50 keeps the token working); that case gets
    /// the notice of ``showsRequiredNotice(hasLoaded:isRequired:isEnforcedByServer:)``.
    public nonisolated static func shouldGate(hasLoaded: Bool, isEnforcedByServer: Bool) -> Bool {
        hasLoaded && isEnforcedByServer
    }

    /// Whether the dashboard shows the non-blocking notice: the due date has
    /// passed (a new sign-in would be refused), but the server still serves
    /// this session. Not hideable; it goes with the factor.
    public nonisolated static func showsRequiredNotice(
        hasLoaded: Bool,
        isRequired: Bool,
        isEnforcedByServer: Bool
    ) -> Bool {
        hasLoaded && isRequired && !isEnforcedByServer
    }
}

/// The store's handle on the client's second-factor hold
/// (`APIClient+MfaEnrollmentHold`). Production wires the live client; tests
/// and previews use ``none`` or their own closures.
public struct MfaEnrollmentHoldControl: Sendable {
    public let engage: @Sendable () async -> Void
    public let release: @Sendable () async -> Void
    /// Whether the hold applies to the stored session right now: the one
    /// truth the gate mirrors.
    public let isHeld: @Sendable () async -> Bool
    /// Drops the client's shared `/api/auth/me` answer before a re-check.
    public let forgetAccountRead: @Sendable () async -> Void
    /// #199: hands `mfaEnrollment.openPaths` to the hold (`nil`: the
    /// built-in list).
    public let adoptOpenPaths: @Sendable ([MfaOpenPath]?) async -> Void

    public init(
        engage: @escaping @Sendable () async -> Void,
        release: @escaping @Sendable () async -> Void,
        isHeld: @escaping @Sendable () async -> Bool = { false },
        forgetAccountRead: @escaping @Sendable () async -> Void = {},
        adoptOpenPaths: @escaping @Sendable ([MfaOpenPath]?) async -> Void = { _ in }
    ) {
        self.engage = engage
        self.release = release
        self.isHeld = isHeld
        self.forgetAccountRead = forgetAccountRead
        self.adoptOpenPaths = adoptOpenPaths
    }

    public static let none = MfaEnrollmentHoldControl(engage: {}, release: {})

    public static func live(_ api: APIClient) -> MfaEnrollmentHoldControl {
        MfaEnrollmentHoldControl(
            engage: { await api.engageMfaEnrollmentHold() },
            release: { await api.releaseMfaEnrollmentHold() },
            isHeld: { await api.isMfaEnrollmentHeld },
            forgetAccountRead: { await api.invalidateAuthMeSnapshot() },
            adoptOpenPaths: { await api.setMfaEnrollmentOpenPaths($0) }
        )
    }
}
