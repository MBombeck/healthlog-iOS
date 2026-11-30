import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

// The email channel in the app (server answers to the 1.50 pack). `GET` and
// `PUT /api/settings/email` and `POST /api/settings/email/test` answer the
// app's bearer token. Real `APIClient` over `MockURLProtocol`; fixtures follow
// `src/app/api/settings/email/route.ts`, `.../email/test/route.ts` and the
// OpenAPI schemas `EmailChannelResponse`, `EmailChannelPutRequest`,
// `ChannelTestResponse` at `release/v1.50.0`.

@Suite("Server 1.50: the email channel in the app", .serialized, .mockURLSession)
@MainActor
struct EmailChannelTests {
    private static func makeAPI() -> APIClient {
        APIClient(
            environment: AppEnvironment(
                baseURL: URL(string: "https://test.healthlog.local")!,
                bundleID: "dev.healthlog.app",
                appVersion: "0.5.0",
                buildNumber: "1"
            ),
            keychain: InMemoryKeychain(),
            sessionConfiguration: .mock()
        )
    }

    private static func makeStore() -> EmailChannelStore {
        EmailChannelStore(repo: EmailChannelRepository(api: makeAPI()))
    }

    private nonisolated static func respond(_ req: URLRequest, _ status: Int, _ json: String) -> (HTTPURLResponse, Data?) {
        (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
    }

    private nonisolated static func ok(_ req: URLRequest, _ data: String) -> (HTTPURLResponse, Data?) {
        respond(req, 200, #"{"data":"# + data + #","error":null}"#)
    }

    private nonisolated static func body(of req: URLRequest) -> [String: Any] {
        var data = req.httpBody ?? Data()
        if data.isEmpty, let stream = req.httpBodyStream {
            stream.open()
            defer { stream.close() }
            let size = 4096
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
            defer { buffer.deallocate() }
            while stream.hasBytesAvailable {
                let read = stream.read(buffer, maxLength: size)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    private static func status(_ error: HLError?) -> Int? {
        if case let .server(status, _, _) = error { return status }
        return nil
    }

    private nonisolated static let saved = #"{"enabled":true,"recipient":"person@example.org","smtpConfigured":true}"#
    private nonisolated static let fresh = #"{"enabled":false,"recipient":"","smtpConfigured":true}"#
    private nonisolated static let noSMTP = #"{"enabled":false,"recipient":"","smtpConfigured":false}"#

    // MARK: - GET

    @Test("GET reads the address, the switch and whether the instance can send; the card follows smtpConfigured")
    func get() async throws {
        nonisolated(unsafe) var asked: [String] = []
        MockURLProtocol.install { req in
            asked.append("\(req.httpMethod ?? "") \(req.url?.path ?? "")")
            return Self.ok(req, Self.saved)
        }
        let config = try await EmailChannelRepository(api: Self.makeAPI()).config()
        #expect(config == EmailChannelConfig(enabled: true, recipient: "person@example.org", smtpConfigured: true))
        #expect(asked == ["GET /api/settings/email"])

        let store = Self.makeStore()
        #expect(!store.showsCard, "no way in before the server has answered")
        await store.load()
        #expect(store.showsCard)
    }

    @Test("an account that never saved a channel reads the empty form, and the card stands")
    func getFresh() async {
        MockURLProtocol.install { req in Self.ok(req, Self.fresh) }
        let store = Self.makeStore()
        await store.load()
        #expect(store.config == EmailChannelConfig(enabled: false, recipient: "", smtpConfigured: true))
        #expect(store.showsCard)
    }

    @Test("without SMTP there is no card; a missing or mistyped flag reads as no SMTP; a failed read offers none")
    func gate() async throws {
        MockURLProtocol.install { req in Self.ok(req, Self.noSMTP) }
        let store = Self.makeStore()
        await store.load()
        #expect(store.config?.smtpConfigured == false)
        #expect(!store.showsCard)

        let decoder = JSONDecoder.hlDefault
        let missing = try decoder.decode(EmailChannelConfig.self, from: Data(#"{"enabled":true,"recipient":"a@b.example"}"#.utf8))
        #expect(!missing.smtpConfigured)
        let mistyped = try decoder.decode(EmailChannelConfig.self, from: Data(#"{"smtpConfigured":"yes"}"#.utf8))
        #expect(!mistyped.smtpConfigured && mistyped.recipient.isEmpty && !mistyped.enabled)

        MockURLProtocol.install { req in Self.respond(req, 403, #"{"data":null,"error":"Forbidden"}"#) }
        let failed = Self.makeStore()
        await failed.load()
        #expect(failed.config == nil && !failed.showsCard)
    }

    // MARK: - PUT

    @Test("PUT sends the address and the switch, then reads the channel again")
    func put() async {
        nonisolated(unsafe) var sent: [String: Any] = [:]
        nonisolated(unsafe) var calls: [String] = []
        MockURLProtocol.install { req in
            calls.append("\(req.httpMethod ?? "") \(req.url?.path ?? "")")
            if req.httpMethod == "PUT" {
                sent = Self.body(of: req)
                return Self.ok(req, #"{"saved":true}"#)
            }
            return Self.ok(req, Self.saved)
        }
        let store = Self.makeStore()
        await store.save(recipient: "person@example.org", enabled: true)
        #expect(sent["recipient"] as? String == "person@example.org")
        #expect(sent["enabled"] as? Bool == true)
        #expect(sent.count == 2)
        #expect(calls == ["PUT /api/settings/email", "GET /api/settings/email"])
        #expect(store.error == nil)
        #expect(store.config?.recipient == "person@example.org")
    }

    @Test("a refused address (422) shows its error and keeps the card")
    func putInvalid() async {
        MockURLProtocol.install { req in
            req.httpMethod == "PUT"
                ? Self.respond(req, 422, #"{"data":null,"error":"Invalid data"}"#)
                : Self.ok(req, Self.fresh)
        }
        let store = Self.makeStore()
        await store.load()
        await store.save(recipient: "not-an-address", enabled: true)
        #expect(Self.status(store.error) == 422)
        #expect(store.showsCard)
    }

    @Test("400 without SMTP: the save is refused, the channel is read again and the card goes away")
    func putWithoutSMTP() async {
        nonisolated(unsafe) var smtp = true
        nonisolated(unsafe) var gets = 0
        MockURLProtocol.install { req in
            if req.httpMethod == "PUT" {
                smtp = false
                return Self.respond(req, 400, #"{"data":null,"error":"Email is not configured on this instance"}"#)
            }
            gets += 1
            return Self.ok(req, smtp ? Self.fresh : Self.noSMTP)
        }
        let store = Self.makeStore()
        await store.load()
        #expect(store.showsCard)
        await store.save(recipient: "person@example.org", enabled: true)
        #expect(Self.status(store.error) == 400)
        #expect(gets == 2, "the refusal is the instance's: the channel is read again")
        #expect(!store.showsCard)
    }

    // MARK: - Test mail

    @Test("the test posts once to the test route and reports the accepted mail")
    func test() async {
        nonisolated(unsafe) var calls: [String] = []
        MockURLProtocol.install { req in
            calls.append("\(req.httpMethod ?? "") \(req.url?.path ?? "")")
            return Self.ok(req, #"{"sent":true}"#)
        }
        let store = Self.makeStore()
        await store.sendTest()
        #expect(calls == ["POST /api/settings/email/test"])
        #expect(store.testSucceeded)
        #expect(store.error == nil && store.testFailure == nil)
    }

    @Test("a 502 names the mail server's part and its SMTP code, and is not sent again")
    func failure() async {
        nonisolated(unsafe) var posts = 0
        MockURLProtocol.install { req in
            posts += 1
            return Self.respond(req, 502, #"""
            {"data":null,"error":"The mail server rejected the message.","meta":{"errorCode":"upstream_rejected","smtpCode":550}}
            """#)
        }
        let store = Self.makeStore()
        await store.sendTest()
        #expect(posts == 1)
        #expect(!store.testSucceeded && store.error == nil)
        #expect(store.testFailure == NotificationChannelTestFailure(reason: .upstreamRejected, smtpCode: 550))
        let sentence = EmailChannelCard.failureSentence(NotificationChannelTestFailure(reason: .upstreamRejected, smtpCode: 550))
        #expect(sentence.contains("550") && !sentence.hasPrefix("notifications."))
        // Every cause the route names has words of its own; none says "relay".
        let reasons: [NotificationChannelTestFailure.Reason] = [
            .credentialsRejected, .upstreamRejected, .upstreamError, .timeout, .connectionFailed
        ]
        let sentences = reasons.map { EmailChannelCard.failureSentence(NotificationChannelTestFailure(reason: $0)) }
        #expect(Set(sentences).count == reasons.count)
        #expect(!sentences.contains { $0.hasPrefix("notifications.") || $0.localizedCaseInsensitiveContains("relay") })
    }

    @Test("400 on the test without SMTP: an error, the channel read again, no card")
    func withoutSMTP() async {
        MockURLProtocol.install { req in
            req.httpMethod == "POST"
                ? Self.respond(req, 400, #"{"data":null,"error":"Email is not configured on this instance"}"#)
                : Self.ok(req, Self.noSMTP)
        }
        let store = Self.makeStore()
        await store.sendTest()
        #expect(Self.status(store.error) == 400)
        #expect(!store.testSucceeded && !store.showsCard)
    }

    // MARK: - The card's rules

    @Test("switched on needs an address; the test goes only to what is saved")
    func cardRules() {
        typealias Card = EmailChannelCard
        #expect(Card.validationMessage(enabled: true, recipient: "  ") != nil)
        #expect(Card.validationMessage(enabled: true, recipient: "a@b.example") == nil)
        #expect(Card.validationMessage(enabled: false, recipient: "") == nil)
        let saved = EmailChannelConfig(enabled: true, recipient: "a@b.example", smtpConfigured: true)
        #expect(Card.canTest(saved: saved, enabled: true, recipient: " a@b.example "))
        #expect(!Card.canTest(saved: saved, enabled: true, recipient: "other@b.example"))
        #expect(!Card.canTest(saved: saved, enabled: false, recipient: "a@b.example"))
        #expect(!Card.canTest(saved: nil, enabled: true, recipient: "a@b.example"))
        #expect(!Card.canTest(
            saved: EmailChannelConfig(enabled: false, recipient: "a@b.example", smtpConfigured: true),
            enabled: true, recipient: "a@b.example"
        ))
    }

    // MARK: - The way in from the overview

    @Test("the overview's email row leads to Notifications: offered is the server's word for SMTP")
    func overviewRoute() {
        typealias Presentation = IntegrationOverviewPresentation
        let offered = IntegrationOverviewItem(key: "email", group: "channel", setUp: false, offered: true)
        let notOffered = IntegrationOverviewItem(key: "email", group: "channel", setUp: false, offered: false)
        #expect(Presentation.addRoute(offered) == .notifications)
        #expect(Presentation.addLine(offered) != String(localized: "integration.dawarich.webOnly"))
        // Not offered (no SMTP): never on the "Add" list, so there is no way in.
        #expect(IntegrationOverview(items: [notOffered]).addable.isEmpty)
        #expect(IntegrationOverview(items: [offered]).addable == [offered])
    }

    @Test("the email test route is one whose refusal carries its cause")
    func refusalOptIn() {
        #expect(APIRefusalDetail.channelTestPaths.contains(EmailChannelRepository.testPath))
    }
}

// swiftlint:enable force_unwrapping
