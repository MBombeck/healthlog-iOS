import Foundation
import Testing
#if canImport(UserNotifications) && canImport(UIKit)
    @testable import HealthLog

    // swiftlint:disable force_unwrapping

    /// **Beta 328: `POST /api/devices` answered 422 ("64 bis 200 Zeichen")**
    /// because the push-to-start token of the Live Activity had 256 hex
    /// digits, and the whole registration fell with it: push, relay and Live
    /// Activity. A token outside the server's range is now left out and the
    /// rest goes; a 422 the app cannot place goes once more without any Live
    /// Activity token.
    @Suite("Device registration: token bounds", .serialized, .mockURLSession)
    @MainActor
    struct DeviceTokenBoundsTests {
        private static let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.0",
            buildNumber: "1"
        )

        private static func hex(_ count: Int) -> String {
            String(repeating: "a", count: count)
        }

        private static func start(tokenLength: Int) -> RelayLiveActivityStart {
            RelayLiveActivityStart(
                token: hex(tokenLength),
                statement: .init(instanceId: "inst", tokenTag: "tag", laTokenTag: "latag", iat: 1),
                signature: "sig"
            )
        }

        private static func fields(startLength: Int?) -> DeviceRegistrationPushFields {
            var fields = DeviceRegistrationPushFields(relayConsent: RelayConsentRecord(granted: true, textVersion: "2026-11-22"))
            if let startLength { fields.liveActivityStart = .some(start(tokenLength: startLength)) }
            return fields
        }

        private final class Clock {
            var now = Date(timeIntervalSince1970: 1_795_000_000)
        }

        private func makeService(clock: Clock) throws -> (NotificationService, UserDefaults) {
            let (service, defaults) = try makeService()
            service.registrationClock = { clock.now }
            return (service, defaults)
        }

        private func makeService() throws -> (NotificationService, UserDefaults) {
            let keychain = InMemoryKeychain()
            try keychain.setString("token", forKey: KeychainKey.authToken)
            let api = APIClient(environment: Self.env, keychain: keychain, sessionConfiguration: .mock())
            let owner = InMemoryKeychain()
            try owner.setString("usr_a", forKey: KeychainKey.userID)
            let defaults = try #require(UserDefaults(suiteName: "test.tokenbounds.\(UUID().uuidString)"))
            let service = NotificationService(
                api: api,
                environment: Self.env,
                keychain: owner,
                deepLinks: DeepLinkRouter(router: AppRouter(), isAuthenticated: { true }),
                defaults: defaults
            )
            let clock = Date(timeIntervalSince1970: 1_795_000_000)
            service.registrationClock = { clock }
            return (service, defaults)
        }

        private nonisolated static func body(of request: URLRequest) -> [String: Any]? {
            var data = request.httpBody
            if data == nil, let stream = request.httpBodyStream {
                stream.open()
                var buffer = [UInt8](repeating: 0, count: 64 * 1024)
                let count = stream.read(&buffer, maxLength: buffer.count)
                stream.close()
                data = count > 0 ? Data(buffer.prefix(count)) : nil
            }
            return data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }

        private nonisolated static func answer(_ request: URLRequest, status: Int, json: String = "") -> (HTTPURLResponse, Data) {
            (
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: status,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!,
                Data(json.utf8)
            )
        }

        // MARK: The ranges

        @Test("push-to-start: 64 up to the plausibility bound 512; update tokens 8...256")
        func ranges() {
            #expect(DeviceTokenBounds.pushToStart == 64 ... 512)
            #expect(DeviceTokenBounds.liveActivityUpdate == 8 ... 256)
        }

        @Test("a push-to-start token of 256 goes; 600 is left out, with field and length but no value", arguments: [
            (63, false), (64, true), (200, true), (256, true), (512, true), (513, false), (600, false)
        ])
        func pushToStartBounds(length: Int, kept: Bool) {
            var dropped: [DeviceTokenBounds.Dropped] = []
            let bounded = DeviceTokenBounds.bounded(Self.fields(startLength: length), dropped: &dropped)
            if kept {
                #expect(bounded.liveActivityStart == .some(Self.start(tokenLength: length)))
                #expect(dropped.isEmpty)
            } else {
                #expect(bounded.liveActivityStart == nil, "omitted, not withdrawn")
                #expect(dropped == [.init(field: "liveActivityStart.token", length: length, allowed: 64 ... 512)])
            }
            // The rest of the body stays as it was.
            #expect(bounded.relayConsent == RelayConsentRecord(granted: true, textVersion: "2026-11-22"))
        }

        @Test("a withdrawal carries no token and always goes")
        func withdrawalGoes() {
            var fields = DeviceRegistrationPushFields()
            fields.liveActivityStart = .some(nil)
            var dropped: [DeviceTokenBounds.Dropped] = []
            #expect(DeviceTokenBounds.bounded(fields, dropped: &dropped).liveActivityStart == .some(nil))
            #expect(dropped.isEmpty)
        }

        @Test("update tokens over 256 are left out one by one, the others stay")
        func updateTokenBounds() {
            var dropped: [DeviceTokenBounds.Dropped] = []
            #expect(DeviceTokenBounds.bounded(liveActivityPushToken: Self.hex(300), dropped: &dropped) == nil)
            #expect(DeviceTokenBounds.bounded(liveActivityPushToken: Self.hex(160), dropped: &dropped) == Self.hex(160))
            let slot = Date(timeIntervalSince1970: 1_795_000_000)
            let list = DeviceTokenBounds.bounded(liveActivityTokens: [
                LiveActivityTokenWire(token: Self.hex(160), medicationId: "m1", slotInstant: slot),
                LiveActivityTokenWire(token: Self.hex(257), medicationId: "m2", slotInstant: slot)
            ], dropped: &dropped)
            #expect(list?.map(\.medicationId) == ["m1"])
            #expect(DeviceTokenBounds.bounded(liveActivityTokens: nil, dropped: &dropped) == nil)
            var fields = DeviceRegistrationPushFields()
            fields.relayStartedActivities = [
                RelayStartedActivityToken(token: Self.hex(160), proof: nil),
                RelayStartedActivityToken(token: Self.hex(400), proof: nil)
            ]
            #expect(DeviceTokenBounds.bounded(fields, dropped: &dropped).relayStartedActivities.map(\.token) == [Self.hex(160)])
            #expect(dropped.map(\.field) == ["liveActivityPushToken", "liveActivityTokens[].token", "liveActivityTokens[].token"])
            #expect(dropped.map(\.length) == [300, 257, 400])
        }

        // MARK: The registration

        @Test("a 600-digit push-to-start token stays out of the body, the APNs token and the relay consent go")
        func registrationWithoutNonsenseToken() async throws {
            nonisolated(unsafe) var bodies: [[String: Any]] = []
            MockURLProtocol.install { req in
                if req.targets("/api/devices"), let body = Self.body(of: req) { bodies.append(body) }
                return Self.answer(req, status: 200)
            }
            let (service, defaults) = try makeService()
            service.relayRegistrationProvider = { _ in Self.fields(startLength: 600) }
            await service.didRegister(deviceToken: Data(repeating: 0x31, count: 32))
            #expect(bodies.count == 1)
            #expect(bodies.first?["liveActivityStart"] == nil)
            #expect(bodies.first?["apnsToken"] as? String == String(repeating: "31", count: 32))
            #expect(bodies.first?["relayConsent"] != nil)
            #expect(NotificationService.loadSentRegistration(from: defaults) != nil, "the registration counts as sent")
        }

        @Test("beta 328: the real 256-digit token goes; a server up to 1.49.0 answers 422, exactly one retry without it registers")
        func unknownRefusalRetriesOnce() async throws {
            nonisolated(unsafe) var bodies: [[String: Any]] = []
            let refusal = #"{"data":null,"error":"Der Wert liegt außerhalb des erlaubten Bereichs."}"#
            MockURLProtocol.install { req in
                guard req.targets("/api/devices"), let body = Self.body(of: req) else { return Self.answer(req, status: 200) }
                bodies.append(body)
                return body["liveActivityStart"] == nil ? Self.answer(req, status: 200) : Self.answer(req, status: 422, json: refusal)
            }
            let (service, defaults) = try makeService()
            service.relayRegistrationProvider = { _ in Self.fields(startLength: 256) }
            await service.didRegister(deviceToken: Data(repeating: 0x32, count: 32))
            #expect(bodies.count == 2, "one retry, no more")
            let sent = bodies.first?["liveActivityStart"] as? [String: Any]
            #expect((sent?["token"] as? String)?.count == 256, "the real token is sent")
            #expect(bodies.last?["liveActivityStart"] == nil)
            #expect(bodies.last?["relayConsent"] != nil)
            #expect(NotificationService.loadSentRegistration(from: defaults) != nil)
            #expect(service.lastRegistrationSnapshot?.lastRegistrationServerStatus == 200)
        }

        // MARK: No 422 loop (review of build 331)

        /// A server up to 1.49.0: any body with a Live Activity start token is
        /// refused, one without registers.
        private nonisolated static func oldServer(_ bodies: @escaping @Sendable ([String: Any]) -> Void) -> MockURLProtocol.Handler {
            let refusal = #"{"data":null,"error":"Der Wert liegt außerhalb des erlaubten Bereichs."}"#
            return { req in
                guard req.targets("/api/devices"), let body = Self.body(of: req) else { return Self.answer(req, status: 200) }
                bodies(body)
                return body["liveActivityStart"] == nil ? Self.answer(req, status: 200) : Self.answer(req, status: 422, json: refusal)
            }
        }

        @Test("a server up to 1.49.0: the refused body is remembered, so the next foregrounds post nothing instead of two requests each")
        func refusedBodyIsNotSentAgain() async throws {
            nonisolated(unsafe) var bodies: [[String: Any]] = []
            MockURLProtocol.install(Self.oldServer { bodies.append($0) })
            let clock = Clock()
            let (service, defaults) = try makeService(clock: clock)
            // The start statement stays due: the server never took it.
            service.relayRegistrationProvider = { _ in Self.fields(startLength: 256) }
            let token = Data(repeating: 0x35, count: 32)

            await service.didRegister(deviceToken: token)
            #expect(bodies.count == 2, "the full body, then once without the token")
            #expect(defaults.string(forKey: NotificationService.refusedLiveActivityTokensDefaultsKey) != nil)

            let later: [TimeInterval] = [5, 30, 240]
            for minutes in later {
                clock.now = Date(timeIntervalSince1970: 1_795_000_000 + minutes * 60)
                await service.didRegister(deviceToken: token)
            }
            #expect(bodies.count == 2, "no 422 loop: the same tokens are not offered again")

            // A day later the registration is refreshed as always, without the token.
            clock.now = Date(timeIntervalSince1970: 1_795_000_000 + 25 * 3600)
            await service.didRegister(deviceToken: token)
            #expect(bodies.count == 3)
            #expect(bodies.last?["liveActivityStart"] == nil)
            #expect(service.lastRegistrationSnapshot?.lastRegistrationServerStatus == 200)
        }

        @Test("the refusal holds across a relaunch, and only until a token changes")
        func refusalEndsWithTheToken() async throws {
            nonisolated(unsafe) var bodies: [[String: Any]] = []
            MockURLProtocol.install(Self.oldServer { bodies.append($0) })
            let clock = Clock()
            let (service, defaults) = try makeService(clock: clock)
            service.relayRegistrationProvider = { _ in Self.fields(startLength: 256) }
            let token = Data(repeating: 0x36, count: 32)
            await service.didRegister(deviceToken: token)
            #expect(bodies.count == 2)

            // The next launch reads the same defaults.
            let keychain = InMemoryKeychain()
            try keychain.setString("token", forKey: KeychainKey.authToken)
            let owner = InMemoryKeychain()
            try owner.setString("usr_a", forKey: KeychainKey.userID)
            let relaunched = NotificationService(
                api: APIClient(environment: Self.env, keychain: keychain, sessionConfiguration: .mock()),
                environment: Self.env,
                keychain: owner,
                deepLinks: DeepLinkRouter(router: AppRouter(), isAuthenticated: { true }),
                defaults: defaults
            )
            relaunched.registrationClock = { clock.now }
            relaunched.relayRegistrationProvider = { _ in Self.fields(startLength: 256) }
            clock.now = clock.now.addingTimeInterval(600)
            await relaunched.didRegister(deviceToken: token)
            #expect(bodies.count == 2, "a cold start does not start the loop again")

            // A new push-to-start token is a new question: asked once.
            relaunched.relayRegistrationProvider = { _ in Self.fields(startLength: 200) }
            await relaunched.didRegister(deviceToken: token)
            #expect(bodies.count == 4)
            #expect(((bodies[2]["liveActivityStart"] as? [String: Any])?["token"] as? String)?.count == 200)
            await relaunched.didRegister(deviceToken: token)
            #expect(bodies.count == 4)
        }

        @Test("update path: once the server takes the tokens (1.50), the refusal is forgotten")
        func refusalIsForgottenWhenTaken() async throws {
            nonisolated(unsafe) var bodies: [[String: Any]] = []
            MockURLProtocol.install(Self.oldServer { bodies.append($0) })
            let (service, defaults) = try makeService()
            service.relayRegistrationProvider = { _ in Self.fields(startLength: 256) }
            let token = Data(repeating: 0x37, count: 32)
            await service.didRegister(deviceToken: token)
            #expect(defaults.string(forKey: NotificationService.refusedLiveActivityTokensDefaultsKey) != nil)

            // The server was updated; the operator's forced registration, or
            // any new token, offers the full body again.
            MockURLProtocol.install { req in
                if req.targets("/api/devices"), let body = Self.body(of: req) { bodies.append(body) }
                return Self.answer(req, status: 200)
            }
            _ = await service.forceRefreshRegistration()
            #expect(bodies.last?["liveActivityStart"] != nil, "a forced registration is not held back")
            #expect(defaults.string(forKey: NotificationService.refusedLiveActivityTokensDefaultsKey) == nil)
        }

        @Test("the token fingerprint: the same tokens in any order, nothing without tokens, another account apart")
        func tokenFingerprint() {
            typealias Service = NotificationService
            func state(direct: String?) -> Service.RegistrationState {
                Service.RegistrationState(
                    tokenHex: Self.hex(64), env: .sandbox, liveActivityPushToken: direct, liveActivityTokens: nil, pushFingerprint: ""
                )
            }
            let none = Service.liveActivityTokenFingerprint(state(direct: nil), pushFields: Self.fields(startLength: nil), owner: "a")
            #expect(none == nil)
            let start = Service.liveActivityTokenFingerprint(state(direct: nil), pushFields: Self.fields(startLength: 256), owner: "a")
            #expect(start != nil)
            #expect(start == Service.liveActivityTokenFingerprint(
                state(direct: nil),
                pushFields: Self.fields(startLength: 256),
                owner: "a"
            ))
            #expect(start != Service.liveActivityTokenFingerprint(
                state(direct: nil),
                pushFields: Self.fields(startLength: 200),
                owner: "a"
            ))
            #expect(start != Service.liveActivityTokenFingerprint(
                state(direct: nil),
                pushFields: Self.fields(startLength: 256),
                owner: "b"
            ))
            #expect(start != Service.liveActivityTokenFingerprint(
                state(direct: Self.hex(64)),
                pushFields: Self.fields(startLength: 256),
                owner: "a"
            ))
        }

        // MARK: The direct token on the server's "no"

        @Test("#196: /me keeps saying the direct token is missing: it goes again once per token and day, not on every reading")
        func directTokenResendIsBraked() async throws {
            nonisolated(unsafe) var posts = 0
            MockURLProtocol.install { req in
                if req.targets("/api/devices") { posts += 1 }
                return Self.answer(req, status: 200)
            }
            let clock = Clock()
            let (service, _) = try makeService(clock: clock)
            service.liveActivityPushToStartToken = Self.hex(64)
            await service.didRegister(deviceToken: Data(repeating: 0x38, count: 32))
            let registered = posts

            await service.resendLiveActivityPushToken()
            #expect(posts == registered + 1, "the first no sends it again")
            for _ in 0 ..< 5 {
                clock.now = clock.now.addingTimeInterval(600)
                await service.resendLiveActivityPushToken()
            }
            #expect(posts == registered + 1, "every further reading of the same day sends nothing")

            clock.now = clock.now.addingTimeInterval(LiveActivityResendBrake.interval)
            await service.resendLiveActivityPushToken()
            #expect(posts == registered + 2, "a day later once more")

            service.liveActivityPushToStartToken = Self.hex(80)
            await service.resendLiveActivityPushToken()
            #expect(posts == registered + 3, "a new token is another question")
        }

        @Test("a push-field refusal (devices.push.*) and a body without Live Activity tokens are not sent again")
        func noRetryWithoutCause() async throws {
            nonisolated(unsafe) var posts = 0
            let pushRefusal = #"{"data":null,"error":"refused","meta":{"errorCode":"devices.push.consent_invalid"}}"#
            MockURLProtocol.install { req in
                if req.targets("/api/devices") { posts += 1 }
                return Self.answer(req, status: 422, json: pushRefusal)
            }
            let (service, _) = try makeService()
            service.relayRegistrationProvider = { _ in Self.fields(startLength: 160) }
            await service.didRegister(deviceToken: Data(repeating: 0x33, count: 32))
            #expect(posts == 1)

            MockURLProtocol.install { req in
                if req.targets("/api/devices") { posts += 1 }
                return Self.answer(req, status: 422, json: #"{"data":null,"error":"bad"}"#)
            }
            let (plain, _) = try makeService()
            await plain.didRegister(deviceToken: Data(repeating: 0x34, count: 32))
            #expect(posts == 2, "nothing to leave out: the error stands")
        }
    }
#endif
