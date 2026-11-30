import Foundation
import Testing
#if canImport(UserNotifications) && canImport(UIKit)
    @testable import HealthLog

    // swiftlint:disable force_unwrapping

    /// Contract 1.49.0 (part 1, 1.3) on `POST /api/devices`: the local runway
    /// in the body, the takeover 409 and the daily binding limit.
    @Suite("Device registration: contract 1.49.0", .serialized, .mockURLSession)
    @MainActor
    struct DeviceRegistrationContract149Tests {
        private static let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.0",
            buildNumber: "1"
        )

        private let now = Date(timeIntervalSince1970: 1_795_000_000)

        private func makeService() throws -> (NotificationService, UserDefaults) {
            let keychain = InMemoryKeychain()
            try keychain.setString("token", forKey: KeychainKey.authToken)
            let api = APIClient(environment: Self.env, keychain: keychain, sessionConfiguration: .mock())
            let owner = InMemoryKeychain()
            try owner.setString("usr_a", forKey: KeychainKey.userID)
            let defaults = try #require(UserDefaults(suiteName: "test.reg149.\(UUID().uuidString)"))
            let service = NotificationService(
                api: api,
                environment: Self.env,
                keychain: owner,
                deepLinks: DeepLinkRouter(router: AppRouter(), isAuthenticated: { true }),
                defaults: defaults
            )
            let clock = now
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

        private nonisolated static func answer(_ request: URLRequest, status: Int, json: String = "", headers: [String: String] = [:]) -> (
            HTTPURLResponse, Data
        ) {
            var fields = headers
            fields["Content-Type"] = "application/json"
            return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)!, Data(json.utf8))
        }

        @MainActor
        final class Codes {
            var seen: [String] = []
        }

        // MARK: localRunwayUntil

        @Test("a client device names its plan's reach, a server device clears it, an undecided one says nothing")
        func runwayInBody() async throws {
            nonisolated(unsafe) var bodies: [[String: Any]] = []
            MockURLProtocol.install { req in
                if req.targets("/api/devices"), let body = Self.body(of: req) { bodies.append(body) }
                return Self.answer(req, status: 200)
            }
            let (service, _) = try makeService()
            let reach = now.addingTimeInterval(9 * 86400)
            service.localRunwayCoverageEnd = { _ in reach }
            await service.didRegister(deviceToken: Data(repeating: 0x21, count: 32))
            #expect(bodies.count == 1)
            #expect(!bodies[0].keys.contains("localRunwayUntil"), "update path: undecided, the body of 1.6")
            await service.noteMedicationDelivery(.delivery(.client))
            #expect(bodies.count == 2)
            #expect(bodies[1]["localRunwayUntil"] as? String == reach.formatted(.iso8601))
            await service.noteMedicationDelivery(.delivery(.server))
            #expect(bodies.count == 3)
            #expect(bodies[2].keys.contains("localRunwayUntil"))
            #expect(bodies[2]["localRunwayUntil"] is NSNull)
        }

        @Test("only repeating triggers: the server's bound of 14 days, and the same day posts nothing again")
        func runwayWithoutCutShortPlan() async throws {
            nonisolated(unsafe) var bodies: [[String: Any]] = []
            MockURLProtocol.install { req in
                if req.targets("/api/devices"), let body = Self.body(of: req) { bodies.append(body) }
                return Self.answer(req, status: 200)
            }
            let (service, _) = try makeService()
            service.medicationDeliveryReport = .delivery(.client)
            service.localRunwayCoverageEnd = { _ in nil }
            await service.didRegister(deviceToken: Data(repeating: 0x22, count: 32))
            #expect(bodies.count == 1)
            let bound = now.addingTimeInterval(DeviceLocalRunway.maximumAhead)
            #expect(bodies[0]["localRunwayUntil"] as? String == bound.formatted(.iso8601))
            // A foreground ten minutes later: the runway moved by minutes, not by a day.
            let later = now.addingTimeInterval(600)
            service.registrationClock = { later }
            await service.reRegisterWithCachedToken()
            #expect(bodies.count == 1)
        }

        // MARK: 409 and 429

        @Test("409 signed_in_elsewhere reaches the store, is not remembered as sent, and the next launch tries again")
        func signedInElsewhere() async throws {
            nonisolated(unsafe) var posts = 0
            let refusal = #"{"data":null,"error":"This device is still signed in to another account. Sign out there first.","#
                + #""meta":{"errorCode":"devices.register.signed_in_elsewhere"}}"#
            MockURLProtocol.install { req in
                if req.targets("/api/devices") { posts += 1 }
                return Self.answer(req, status: 409, json: refusal)
            }
            let (service, defaults) = try makeService()
            let codes = Codes()
            service.relayRegistrationRejected = { codes.seen.append($0) }
            let token = Data(repeating: 0x23, count: 32)
            await service.didRegister(deviceToken: token)
            #expect(codes.seen == ["devices.register.signed_in_elsewhere"])
            #expect(NotificationService.loadSentRegistration(from: defaults) == nil)
            #expect(service.lastRegistrationSnapshot?.lastRegistrationServerStatus == 409)
            await service.didRegister(deviceToken: token)
            #expect(posts == 2, "the same token is posted again")
        }

        @Test("another 409 says nothing to the person")
        func otherConflict() async throws {
            MockURLProtocol.install { req in
                Self.answer(req, status: 409, json: #"{"data":null,"error":"conflict","meta":{"errorCode":"devices.register.other"}}"#)
            }
            let (service, _) = try makeService()
            let codes = Codes()
            service.relayRegistrationRejected = { codes.seen.append($0) }
            await service.didRegister(deviceToken: Data(repeating: 0x24, count: 32))
            #expect(codes.seen.isEmpty)
        }

        @Test("429 on a body with a binding and no short wait is the daily limit; without a binding it is not")
        func dailyLimit() async throws {
            MockURLProtocol.install { req in
                Self.answer(req, status: 429, json: #"{"data":null,"error":"limit","meta":{"errorCode":"devices.push.relay_daily_limit"}}"#)
            }
            let (service, _) = try makeService()
            let codes = Codes()
            service.relayRegistrationRejected = { codes.seen.append($0) }
            await service.didRegister(deviceToken: Data(repeating: 0x25, count: 32))
            #expect(codes.seen.isEmpty, "no binding in the body")
            service.relayRegistrationProvider = { _ in
                DeviceRegistrationPushFields(
                    relayConsent: RelayConsentRecord(granted: true, textVersion: "2026-11-22"),
                    relayBinding: RelayBindingStatement(
                        bindingKey: "k",
                        statement: .init(instanceId: "i", tokenTag: "t", kind: "device", seq: 2, iat: 1),
                        signature: "s"
                    )
                )
            }
            await service.reRegisterWithCachedToken()
            #expect(codes.seen == ["devices.push.relay_daily_limit"])
        }
    }
#endif
