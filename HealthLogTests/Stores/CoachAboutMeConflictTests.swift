import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// M8 (bughunt 6): "About me" sends only what the person changed, and a `409`
/// no longer re-sends the old draft over a change made elsewhere.
@Suite("About me: changed fields only, no blind 409 retry (M8)", .serialized, .mockURLSession)
@MainActor
struct CoachAboutMeConflictTests {
    private nonisolated static let path = "/api/coach/about-me"

    private nonisolated static func dto(_ token: String, allergies: String) -> String {
        #"""
        {"data":{"aboutMe":"Läufer","conditions":"","allergies":"\#(allergies)","coachFocus":"",
        "pendingQuestions":[],"updatedAt":"\#(token)","maxChars":4000,"fieldMaxChars":500}}
        """#
    }

    private nonisolated static func respond(_ req: URLRequest, _ status: Int, _ body: String) -> (HTTPURLResponse, Data?) {
        (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
    }

    private func makeStore() -> CoachAboutMeStore {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.1.0",
            buildNumber: "1"
        )
        let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        return CoachAboutMeStore(repository: CoachAboutMeRepository(api: api))
    }

    @Test("a save sends only the changed field")
    func sendsOnlyChangedFields() async {
        nonisolated(unsafe) var bodies: [[String: Any]] = []
        MockURLProtocol.install { req in
            if req.targets(Self.path, method: "PUT") {
                let raw = req.bodyOrStream().flatMap { try? JSONSerialization.jsonObject(with: $0) }
                bodies.append(raw as? [String: Any] ?? [:])
            }
            return Self.respond(req, 200, Self.dto("T1", allergies: ""))
        }
        let store = makeStore()
        await store.load()
        store.conditions = "Bluthochdruck"
        await store.save()
        #expect(bodies.count == 1)
        #expect(Set(bodies[0].keys) == ["conditions", "baseUpdatedAt"])
        #expect(store.saveOutcome == .saved)
    }

    @Test("a 409 is not re-sent: the fresh state loads and the person's edit stays")
    func conflictRebasesInsteadOfOverwriting() async {
        nonisolated(unsafe) var puts = 0
        nonisolated(unsafe) var gets = 0
        MockURLProtocol.install { req in
            if req.targets(Self.path, method: "PUT") {
                puts += 1
                return Self.respond(req, 409, #"{"data":null,"error":"changed","meta":{"errorCode":"about_me_conflict"}}"#)
            }
            gets += 1
            // The web added an allergy after the editor opened.
            return Self.respond(req, 200, gets == 1 ? Self.dto("T0", allergies: "") : Self.dto("T1", allergies: "Nüsse"))
        }
        let store = makeStore()
        await store.load()
        store.conditions = "Bluthochdruck"
        await store.save()

        #expect(puts == 1, "the old draft is never re-sent blindly")
        #expect(store.saveOutcome == .conflict)
        #expect(store.allergies == "Nüsse", "the change from elsewhere is shown")
        #expect(store.conditions == "Bluthochdruck", "the person's own edit stays for a second save")
        #expect(store.hasChanges)
    }
}

private extension URLRequest {
    /// `URLProtocol` hands a PUT body over as a stream; read it back.
    func bodyOrStream() -> Data? {
        if let body = httpBody { return body }
        guard let stream = httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let size = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: size)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}
