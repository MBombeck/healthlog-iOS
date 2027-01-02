import Foundation
import os

// Aus `APIClient.swift` herausgeloest (reine Verschiebung, kein
// Verhaltenswechsel — PROJECT_GUIDE.md file_length-Disziplin). Die Datei stand seit
// dem Umzug der ISO8601-Helfer bei 999 von 1000 Zeilen; jede weitere Zeile —
// auch ein Kommentar — reisst das `file_length`-Error-Limit. Hier liegen die
// drei Datei-scope-Typen rund um TLS-Pinning und die Probe-Session, die mit
// dem Transport-Kern des Actors nichts zu tun haben.

// MARK: - Pinning Delegate

/// `internal` (not `private`) so the onboarding + Settings server-URL
/// probes can build a one-shot ephemeral `URLSession` that still runs
/// through the same pin-check contract as `APIClient` — see H-2.
/// Probe-side pinning is the only thing standing between an
/// attacker-controlled host and a Keychain write that re-targets the
/// entire authenticated session.
final class PinningDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let pinner: CertificatePinner

    init(pinner: CertificatePinner) {
        self.pinner = pinner
    }

    /// Disposition the delegate applies to a `NSURLAuthenticationMethodServerTrust`
    /// challenge, factored out as a pure value so the security-critical branch
    /// logic is unit-testable without synthesizing a live
    /// ``URLAuthenticationChallenge``.
    enum ServerTrustDisposition: Equatable {
        /// Hand the challenge back to the loading system so its DEFAULT X.509
        /// chain validation runs. The ONLY correct answer for a host we don't
        /// pin — vouching for a raw `URLCredential(trust:)` built from the
        /// UNEVALUATED trust would REPLACE (and thereby skip) system validation,
        /// accepting any attacker cert (audit C1). `.performDefaultHandling` is
        /// NOT a blanket accept: baseline trust eval still rejects untrusted /
        /// self-signed chains.
        case systemDefault
        /// Pinned host whose chain passed baseline eval AND matched a bundled
        /// SPKI pin — accept it explicitly.
        case pinnedValid
        /// Pinned host that FAILED the pin check — reject the connection.
        case pinnedInvalid
    }

    /// Pure disposition-selection for a server-trust challenge. `trustIsValid`
    /// is evaluated lazily so the (comparatively expensive) pin validation only
    /// runs on the pinned path. See ``ServerTrustDisposition`` for the C1
    /// rationale behind the two `.systemDefault` fallbacks.
    static func serverTrustDisposition(
        pinnerEnabled: Bool,
        isPinnedHost: Bool,
        trustIsValid: () -> Bool
    ) -> ServerTrustDisposition {
        // Pinning off entirely (e.g. a self-hoster who shipped no pin set):
        // defer to the system's default trust validation — NOT a blanket
        // accept (audit C1).
        guard pinnerEnabled else { return .systemDefault }
        // Host outside the configured pin set (the demo backend
        // `demo.healthlog.dev`, or any non-configured self-hosted instance):
        // system default trust validation still applies (audit C1).
        guard isPinnedHost else { return .systemDefault }
        return trustIsValid() ? .pinnedValid : .pinnedInvalid
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else
        {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        // Pin set targets the configured cert chain — by default the managed
        // cloud (via `HLPinnedHosts`); a self-hoster rebuilding
        // under their own bundle-id sets their own host(s) + SPKI hashes. Hosts
        // outside the configured list (the demo backend `demo.healthlog.dev`, or
        // any non-configured self-hosted instance), and the pinning-disabled
        // build, fall back to the loading system's DEFAULT X.509 chain
        // validation via `.performDefaultHandling`. This is NOT a blanket
        // accept: an attacker presenting an untrusted / self-signed cert for a
        // non-pinned host is still rejected by baseline trust eval (audit C1 —
        // previously these paths answered with a raw `URLCredential(trust:)`
        // over the UNEVALUATED trust, which SKIPPED validation entirely).
        // Pinned hosts additionally require an SPKI match. Release + Debug both
        // honour this — H-2 closed the Debug-only bypass that previously let
        // Release probe paths through with no pin check at all.
        let host = challenge.protectionSpace.host
        switch Self.serverTrustDisposition(
            pinnerEnabled: pinner.isEnabled,
            isPinnedHost: pinner.isPinnedHost(host),
            trustIsValid: { pinner.validate(trust: trust) }
        ) {
        case .systemDefault:
            completionHandler(.performDefaultHandling, nil)
        case .pinnedValid:
            completionHandler(.useCredential, URLCredential(trust: trust))
        case .pinnedInvalid:
            // Host-only logging is the mandated form ("Server-URLs: nur Host bleibt") — no path/query.
            // swiftlint:disable:next hllog_public_privacy_interpolation
            HLLog.security.error("Cert-Pinning failure for \(challenge.protectionSpace.host, privacy: .public)")
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    /// URLSession copies every header field onto a followed
    /// redirect. A proxy that bounces an unauthenticated request to its own
    /// login host (Cloudflare Access answers 302 to `*.cloudflareaccess.com`)
    /// would otherwise receive the bearer and the proxy secret. Cross-host
    /// redirects keep only the harmless fields; same-host ones pass unchanged.
    func urlSession(
        _: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(ServerAccessHeaders.followedRedirect(
            original: task.originalRequest,
            proposed: request
        ))
    }
}

// MARK: - Attempt trace

/// How long the app's own sessions wait. Production is `.live`; a test hands in
/// short ones to meet a real closed or silent port.
struct APITransportTiming: Sendable {
    var request: TimeInterval = 20
    var resource: TimeInterval = 60
    /// How long a write with a body waits for a connection before it goes to
    /// the caller's queue.
    var writeGrace: Duration = .seconds(5)

    static let live = APITransportTiming()
}

/// Whether one attempt of a request left the device.
///
/// The patient session waits for connectivity, so "no server within reach"
/// (airplane mode, a closed port, a home server away from home) and "the
/// answer never came" both end in `URLError.timedOut`. For a write they are
/// opposites: the first was never sent, the second may be on the server. The
/// transaction metrics tell them apart, and only they do: a transaction whose
/// request never started carried nothing.
///
/// It is the delegate of the single task; everything it does not implement
/// (server trust, redirects) stays with the session's ``PinningDelegate``.
final class AttemptTrace: NSObject, URLSessionTaskDelegate, Sendable {
    private struct State {
        /// `nil` until metrics arrived: unknown counts as sent.
        var requestStarted: Bool?
        var stoppedWaiting = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Only a write waits a limited time; `nil` waits as long as the session.
    private let writeGrace: Duration?

    init(writeGrace: Duration? = nil) {
        self.writeGrace = writeGrace
    }

    /// `false` only when it is certain that no byte of the request went out.
    var mayHaveLeftTheDevice: Bool {
        state.withLock { $0.requestStarted ?? true }
    }

    /// The task was ended here because no connection came up in time.
    var stoppedWaiting: Bool {
        state.withLock { $0.stoppedWaiting }
    }

    func urlSession(_: URLSession, task _: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        // Only a load from the network can say "never sent". Any other (a push,
        // a protocol of its own) leaves it open, and open counts as sent.
        guard !metrics.transactionMetrics.isEmpty,
              metrics.transactionMetrics.allSatisfy({ $0.resourceFetchType == .networkLoad }) else { return }
        let started = metrics.transactionMetrics.contains { $0.requestStartDate != nil }
        state.withLock { $0.requestStarted = started }
    }

    func urlSession(_: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) {
        guard let writeGrace else { return }
        Task { [weak task] in
            try? await Task.sleep(for: writeGrace)
            // A connection came up meanwhile and the body is on its way.
            guard let task, task.state == .running, task.countOfBytesSent == 0 else { return }
            self.state.withLock { $0.stoppedWaiting = true }
            task.cancel()
        }
    }

    /// The failures that say "no connection". Anything else keeps its own name.
    static func isConnectionFailure(_ code: URLError.Code) -> Bool {
        switch code {
        case .timedOut, .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .networkConnectionLost: true
        default: false
        }
    }
}

// MARK: - Probe Session Factory

extension URLSession {
    /// Builds a one-shot ephemeral session for the onboarding +
    /// Settings server-URL probes that respects the same SPKI-pin
    /// contract as the production `APIClient`. Per H-2: the probe
    /// runs *before* Keychain is updated with the candidate URL, so
    /// if the user pastes a managed-cloud-looking host, the
    /// response must come from a server whose
    /// SPKI hash is in the bundled pin set — otherwise an attacker
    /// can flip the entire authenticated session at the probe step.
    ///
    /// Self-hosted hosts fall back to default server-trust validation
    /// (the documented model — the bundled pin set cannot cover BYO
    /// instances). Caller is responsible for `invalidateAndCancel()`.
    static func healthLogProbeSession(pinner: CertificatePinner) -> URLSession {
        let config = DemoMode.guarded(URLSessionConfiguration.ephemeral)
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        APIClient.disableCookies(config)
        let delegate = PinningDelegate(pinner: pinner)
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }
}

// MARK: - Test hook

/// Internal escape-hatch so the `setEnvironment` post-auth guard test can
/// exercise the rejection branch without aborting the Debug test runner via
/// `assertionFailure`. Production code never flips this — the hook only
/// exists to make the guard observable in unit tests.
enum _HLAPIClientTestHook {
    nonisolated(unsafe) static var suppressAssertion: Bool = false
}
