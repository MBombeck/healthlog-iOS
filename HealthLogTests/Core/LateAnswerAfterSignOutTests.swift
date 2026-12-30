import Foundation
@testable import HealthLog
import Testing

/// An answer that is still on the wire when its account signs out reaches no
/// store any more. Around fifty stores take whatever a read brings, so the one
/// place that knows both accounts, ``APIClient``, decides it for all of them.
/// The stubbed server switches the account before it answers, which is the
/// order that did the harm.
@Suite("A read of the account before is not handed on")
struct LateAnswerAfterSignOutTests {
    private struct Row: Codable {
        let value: Int
    }

    private struct World {
        let session = MockURLProtocolSession()
        let keychain = InMemoryKeychain()
        let api: APIClient

        init() throws {
            try keychain.setString("owner-a", forKey: KeychainKey.userID)
            try keychain.setString("token-a", forKey: KeychainKey.authToken)
            api = APIClient(
                environment: AppEnvironment(
                    baseURL: session.baseURL,
                    bundleID: "dev.healthlog.app",
                    appVersion: "1.0.0",
                    buildNumber: "1"
                ),
                keychain: keychain,
                sessionConfiguration: session.configuration
            )
        }

        /// Answers every request with `body`, after `before` ran.
        func answer(_ body: String, status: Int = 200, before: @escaping @Sendable (InMemoryKeychain) -> Void) {
            session.install { [keychain] request in
                before(keychain)
                let url = request.url ?? URL(filePath: "/")
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
                return (response ?? HTTPURLResponse(), Data(body.utf8))
            }
        }
    }

    private static let row = #"{"data":{"value":7},"error":null}"#

    @Test("signed out while it was asked", arguments: [nil, "owner-b"] as [String?])
    func accountHasGone(next: String?) async throws {
        let world = try World()
        defer { world.session.invalidate() }
        world.answer(Self.row) { keychain in
            if let next {
                try? keychain.setString(next, forKey: KeychainKey.userID)
            } else {
                try? keychain.remove(forKey: KeychainKey.userID)
            }
        }
        await #expect(throws: HLError.canceled) {
            let _: Row = try await world.api.send(.get("/api/measurements"))
        }
    }

    @Test("the account that asked gets its answer")
    func sameAccount() async throws {
        let world = try World()
        defer { world.session.invalidate() }
        world.answer(Self.row) { keychain in
            // A refresh in between changes the token, not the account.
            try? keychain.setString("token-a2", forKey: KeychainKey.authToken)
        }
        let row: Row = try await world.api.send(.get("/api/measurements"))
        #expect(row.value == 7)
    }

    @Test("a write keeps its own rules: the server took it, so its answer counts")
    func writes() async throws {
        let world = try World()
        defer { world.session.invalidate() }
        world.answer(Self.row) { try? $0.remove(forKey: KeychainKey.userID) }
        let row: Row = try await world.api.send(.post("/api/measurements", body: Row(value: 7)))
        #expect(row.value == 7)
    }

    @Test("a late refusal closes no module of the next account")
    func lateRefusal() async throws {
        let world = try World()
        defer { world.session.invalidate() }
        let closed = InMemoryKeychain()
        await world.api.setModuleDisabledHandler { try? closed.setString($0, forKey: "module") }
        world.answer(
            #"{"data":null,"error":"off","meta":{"errorCode":"module.disabled","module":"mood"}}"#,
            status: 403
        ) { try? $0.setString("owner-b", forKey: KeychainKey.userID) }
        await #expect(throws: HLError.canceled) {
            let _: Row = try await world.api.send(.get("/api/measurements"))
        }
        #expect(closed.getString(forKey: "module") == nil)
    }

    @Test("what a keychain does not say proves no sign-out")
    func rule() {
        let id = { (text: String) in KeychainRead.found(Data(text.utf8)) }
        #expect(RequestOwnerBinding.hasEnded(for: "a", signedIn: .missing))
        #expect(RequestOwnerBinding.hasEnded(for: "a", signedIn: id("b")))
        #expect(!RequestOwnerBinding.hasEnded(for: "a", signedIn: id(" a ")))
        #expect(!RequestOwnerBinding.hasEnded(for: "a", signedIn: id("")))
        #expect(!RequestOwnerBinding.hasEnded(for: "a", signedIn: .unavailable(-25308)))
        #expect(!RequestOwnerBinding.hasEnded(for: nil, signedIn: id("b")))
        #expect(!RequestOwnerBinding.hasEnded(for: "", signedIn: .missing))
    }
}
