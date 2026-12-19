import Foundation
import Synchronization

/// **The demonstration mode: the app without a server.**
///
/// HealthLog needs a self-hosted server, and someone who has none (App
/// Review, a curious visitor) could see nothing. "Try without a server" on the
/// first onboarding screen starts the app on an invented account that lives
/// entirely in memory: every request is answered on the device, nothing ever
/// leaves it.
///
/// **One state, one switch.** ``isActive`` is the only question. It is a
/// device-local flag next to a sentinel server address (``baseURL``) that no
/// resolver can reach (`.invalid` is reserved for exactly that, RFC 2606).
/// While the flag is on, ``DemoNetworkGuard`` answers every request of every
/// session the app builds: the sentinel host from the fixture world
/// (``responder``), any other host with "not connected", so a stray address
/// can never reach a real server, and demo data can never mix with real data.
///
/// **Ending it.** "End demo" (and "Delete account" and "Sign out" inside the
/// demo) runs the full account teardown, removes the address, the
/// credentials and this flag, and the onboarding starts again. A real sign-in
/// afterwards finds none of it (`DemoModeTeardownTests`).
///
/// Launch arguments play no part here: the UI-test seam (`-uitest-hermetic`)
/// is Debug only and stays separate.
public enum DemoMode {
    /// A host that can never resolve (RFC 2606 `.invalid`).
    public static let host = "demo.healthlog.invalid"

    // swiftlint:disable:next force_unwrapping
    public static let baseURL = URL(string: "https://\(host)")!

    /// The device-local flag. Read on every request, from any thread;
    /// `UserDefaults` is thread-safe.
    public static let activeDefaultsKey = "hl.demo.active"

    public static var isActive: Bool {
        UserDefaults.standard.bool(forKey: activeDefaultsKey)
    }

    /// Switches the mode on or off. The app calls this only from the two
    /// places that own the mode: the start (`AppContainer.enterDemo`) and the
    /// end (`AppContainer.endDemo`).
    public static func setActive(_ active: Bool, defaults: UserDefaults = .standard) {
        if active {
            defaults.set(true, forKey: activeDefaultsKey)
        } else {
            defaults.removeObject(forKey: activeDefaultsKey)
        }
    }

    /// Whether `url` points at the demonstration account.
    public static func isDemoAddress(_ url: URL?) -> Bool {
        url?.host?.lowercased() == host
    }

    /// One answer for the sentinel host.
    public struct Answer: Sendable {
        public let status: Int
        public let contentType: String
        public let body: Data
        /// The rest of a stream that keeps running, after ``tailDelay``.
        public let tail: Data?
        public let tailDelay: TimeInterval

        public init(status: Int, contentType: String, body: Data, tail: Data? = nil, tailDelay: TimeInterval = 0) {
            self.status = status
            self.contentType = contentType
            self.body = body
            self.tail = tail
            self.tailDelay = tailDelay
        }
    }

    public typealias Responder = @Sendable (URLRequest) -> Answer

    private static let responderBox = Mutex<Responder?>(nil)

    /// What answers the sentinel host. Set once by the app target at launch
    /// (the fixture world lives there); without it every request fails.
    public static var responder: Responder? {
        get { responderBox.withLock { $0 } }
        set { responderBox.withLock { $0 = newValue } }
    }

    /// Puts ``DemoNetworkGuard`` in front of a session configuration. Every
    /// session the app builds goes through here; while the mode is off the
    /// guard declines every request and the configuration behaves as before.
    @discardableResult
    public static func guarded(_ configuration: URLSessionConfiguration) -> URLSessionConfiguration {
        let existing = configuration.protocolClasses ?? []
        if !existing.contains(where: { $0 == DemoNetworkGuard.self }) {
            configuration.protocolClasses = [DemoNetworkGuard.self] + existing
        }
        return configuration
    }

    private static let blocksAllNetworkFlag = Atomic<Bool>(false)

    /// A UI test's "network off" (Debug only, `-uitest-offline`): the guard
    /// then refuses every request outside the demo as well, so a test proves
    /// a path needs no network at all.
    public static var blocksAllNetwork: Bool {
        get { blocksAllNetworkFlag.load(ordering: .relaxed) }
        set { blocksAllNetworkFlag.store(newValue, ordering: .relaxed) }
    }

    /// For `URLSession.shared` and the system loaders that use it.
    public static func installGlobalGuard() {
        URLProtocol.registerClass(DemoNetworkGuard.self)
    }
}

/// **No request leaves the device while the demonstration runs.**
///
/// Takes every request while ``DemoMode/isActive``; answers the sentinel host
/// from ``DemoMode/responder`` and fails everything else with
/// `URLError(.notConnectedToInternet)` before any connection is opened.
public final class DemoNetworkGuard: URLProtocol, @unchecked Sendable {
    /// The demo host is taken even after the demo ended: a task the demo
    /// started and the teardown has not reached yet fails here instead of
    /// asking a resolver for it.
    override public class func canInit(with request: URLRequest) -> Bool {
        DemoMode.isActive || DemoMode.blocksAllNetwork || DemoMode.isDemoAddress(request.url)
    }

    override public class func canInit(with task: URLSessionTask) -> Bool {
        DemoMode.isActive || DemoMode.blocksAllNetwork || DemoMode.isDemoAddress(task.currentRequest?.url)
    }

    override public class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    private let state = Mutex<(stopped: Bool, tail: Data?)>((false, nil))

    override public func startLoading() {
        guard DemoMode.isActive, DemoMode.isDemoAddress(request.url), let responder = DemoMode.responder,
              let url = request.url else
        {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let answer = responder(requestWithBody)
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: answer.status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": answer.contentType]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        guard let tail = answer.tail else {
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        state.withLock { $0.tail = tail }
        perform(#selector(deliverTail), with: nil, afterDelay: answer.tailDelay)
    }

    /// A session hands the body as a stream; the fixtures read it as data.
    private var requestWithBody: URLRequest {
        guard request.httpBody == nil, let stream = request.httpBodyStream else { return request }
        var copy = request
        copy.httpBody = Self.read(stream)
        return copy
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16384)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }

    @objc private func deliverTail() {
        let tail: Data? = state.withLock { $0.stopped ? nil : $0.tail }
        guard let tail else { return }
        client?.urlProtocol(self, didLoad: tail)
        client?.urlProtocolDidFinishLoading(self)
    }

    override public func stopLoading() {
        state.withLock { $0.stopped = true }
    }
}
