import Foundation
import Testing
#if canImport(UserNotifications) && canImport(UIKit)
    @testable import HealthLog

    // swiftlint:disable force_unwrapping

    /// Device test 23.11., 11:16: turning the relay off and on again posted
    /// `POST /api/devices` up to five times in a row. One post is in flight at
    /// a time; the calls made meanwhile become one more attempt, built after
    /// the flight landed, and a body the server already has is not sent.
    @Suite("Device registration: one flight, calls gathered", .serialized, .mockURLSession)
    @MainActor
    struct DeviceRegistrationFlightTests {
        private static let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.0",
            buildNumber: "1"
        )
        private static let token = Data(repeating: 0x5A, count: 32)

        /// Counts the posts and holds the first one until released.
        private final class Server: @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            private let gate = DispatchSemaphore(value: 0)
            private let holdsFirst: Bool

            init(holdsFirst: Bool = true) {
                self.holdsFirst = holdsFirst
            }

            var posts: Int {
                lock.withLock { count }
            }

            func post() {
                let number = lock.withLock {
                    count += 1
                    return count
                }
                if number == 1, holdsFirst { _ = gate.wait(timeout: .now() + 5) }
            }

            func release() {
                gate.signal()
            }
        }

        /// The relay's side: a binding stays due until a 2xx took it, and
        /// every body built while it is due signs a new one.
        @MainActor
        private final class Relay {
            var bindingDue = false
            var consentWithdrawalDue = false
            var seq: Int64 = 0
            var accepted: [DeviceRegistrationPushFields] = []

            func fields() -> DeviceRegistrationPushFields {
                var fields = DeviceRegistrationPushFields(pushKey: .key(RelayPushKey(publicKey: "pk")))
                if consentWithdrawalDue {
                    fields.relayConsent = RelayConsentRecord(granted: false, textVersion: "v1")
                } else if bindingDue {
                    seq += 1
                    fields.relayConsent = RelayConsentRecord(granted: true, textVersion: "v1")
                    fields.relayBinding = RelayBindingStatement(
                        bindingKey: "k",
                        statement: .init(instanceId: "i", tokenTag: "t", kind: "device", seq: seq, iat: seq),
                        signature: "s"
                    )
                } else {
                    fields.relayConsent = RelayConsentRecord(granted: true, textVersion: "v1")
                }
                return fields
            }

            func accept(_ fields: DeviceRegistrationPushFields) {
                accepted.append(fields)
                if fields.relayBinding != nil { bindingDue = false }
                if fields.relayConsent?.granted == false { consentWithdrawalDue = false }
            }
        }

        private func makeService(server: Server, relay: Relay? = nil) throws -> NotificationService {
            MockURLProtocol.install { req in
                if req.targets("/api/devices") { server.post() }
                let response = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (response, Data())
            }
            let keychain = InMemoryKeychain()
            try keychain.setString("token", forKey: KeychainKey.authToken)
            let api = APIClient(environment: Self.env, keychain: keychain, sessionConfiguration: .mock())
            let owner = InMemoryKeychain()
            try owner.setString("usr_flight", forKey: KeychainKey.userID)
            let service = try NotificationService(
                api: api,
                environment: Self.env,
                keychain: owner,
                deepLinks: DeepLinkRouter(router: AppRouter(), isAuthenticated: { true }),
                defaults: #require(UserDefaults(suiteName: "test.notif.flight.\(UUID().uuidString)"))
            )
            if let relay {
                service.relayRegistrationProvider = { _ in relay.fields() }
                service.relayRegistrationAccepted = { relay.accept($0) }
            }
            return service
        }

        /// Waits (bounded) until `condition` holds.
        private func waitUntil(_ condition: () -> Bool) async throws {
            for _ in 0 ..< 2000 where !condition() {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(condition())
        }

        /// Lets the waiting tasks reach their call.
        private func settle() async throws {
            for _ in 0 ..< 10 {
                await Task.yield()
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        @Test("five calls while the first post is in flight: one post, the rest is the same body")
        func burstPostsOnce() async throws {
            let server = Server()
            let service = try makeService(server: server)
            let first = Task { await service.didRegister(deviceToken: Self.token) }
            try await waitUntil { server.posts == 1 }
            let others = (0 ..< 4).map { _ in Task { await service.didRegister(deviceToken: Self.token) } }
            try await settle()
            #expect(service.registrationFlight.isBusy)
            server.release()
            await first.value
            for task in others {
                await task.value
            }
            #expect(server.posts == 1)
            #expect(!service.registrationFlight.isBusy)
        }

        @Test("relay on: a burst signs one binding and posts it once")
        func burstSignsOneBinding() async throws {
            let server = Server()
            let relay = Relay()
            relay.bindingDue = true
            let service = try makeService(server: server, relay: relay)
            let first = Task { await service.didRegister(deviceToken: Self.token) }
            try await waitUntil { server.posts == 1 }
            let others = (0 ..< 4).map { _ in Task { await service.reRegisterWithCachedToken() } }
            try await settle()
            server.release()
            await first.value
            for task in others {
                await task.value
            }
            #expect(server.posts == 1, "the body after the binding carries nothing new")
            #expect(relay.seq == 1, "one binding signed, not one per call")
            #expect(relay.accepted.count == 1)
            #expect(relay.accepted.first?.relayBinding?.statement.seq == 1)
        }

        @Test("off, then on while the off is in flight: the withdrawal and then the binding, nothing lost")
        func offThenOnKeepsBoth() async throws {
            let server = Server(holdsFirst: false)
            let relay = Relay()
            let service = try makeService(server: server, relay: relay)
            await service.didRegister(deviceToken: Self.token)
            #expect(server.posts == 1)

            // Off: the withdrawal goes out and is held at the server.
            let gate = Server()
            MockURLProtocol.install { req in
                if req.targets("/api/devices") { gate.post() }
                return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data())
            }
            relay.consentWithdrawalDue = true
            let off = Task { await service.reRegisterWithCachedToken() }
            try await waitUntil { gate.posts == 1 }
            // On, while the off is in flight: the consent is given again and
            // a binding is due; the answer handlers and `/me` ask again.
            let on = Task {
                relay.bindingDue = true
                await service.reRegisterWithCachedToken()
            }
            let more = (0 ..< 3).map { _ in Task { await service.reRegisterWithCachedToken() } }
            try await settle()
            gate.release()
            await off.value
            await on.value
            for task in more {
                await task.value
            }
            #expect(gate.posts == 2, "the withdrawal, then one body with the binding")
            #expect(relay.accepted.dropFirst().map { $0.relayConsent?.granted } == [false, true])
            #expect(relay.accepted.last?.relayBinding != nil, "the binding asked for in flight went out")
            #expect(!relay.bindingDue)
            #expect(relay.seq == 1)
        }

        @Test("a call from inside an attempt is left for the next one and does not wait for itself")
        func reentrantCallDoesNotDeadlock() async {
            final class Runs {
                var values: [Int] = []
            }
            let flight = RegistrationFlight<Int>()
            let runs = Runs()
            let run: @MainActor (Int) async -> Void = { value in
                runs.values.append(value)
                if value == 1 {
                    // Never runs its own closure: the request joins the loop.
                    await flight.submit(2, merge: { _, newer in newer }, run: { _ in runs.values.append(-1) })
                }
            }
            await flight.submit(1, merge: { _, newer in newer }, run: run)
            #expect(runs.values == [1, 2], "the inner request ran after the first, with the loop's own closure")
            #expect(!flight.isBusy)
        }

        @Test("requests gathered during a flight merge: newest token, fresh when any asked")
        func requestsMerge() {
            let waiting = NotificationService.RegistrationRequest(tokenHex: "aa", env: .sandbox, forceFresh: true)
            let newer = NotificationService.RegistrationRequest(tokenHex: "bb", env: .production, forceFresh: false)
            let merged = NotificationService.RegistrationRequest.merge(waiting, newer)
            #expect(merged == .init(tokenHex: "bb", env: .production, forceFresh: true))
        }

        @Test("after a 2xx the one-time parts are gone, the standing parts stay")
        func afterAcceptance() {
            var fields = DeviceRegistrationPushFields(
                medicationDelivery: .delivery(.client),
                pushKey: .key(RelayPushKey(publicKey: "pk")),
                relayConsent: RelayConsentRecord(granted: true, textVersion: "v1"),
                relayBinding: RelayBindingStatement(
                    bindingKey: "k",
                    statement: .init(instanceId: "i", tokenTag: "t", kind: "device", seq: 3, iat: 1),
                    signature: "s"
                )
            )
            fields.liveActivityStart = .some(nil)
            let steady = fields.afterAcceptance
            #expect(steady.relayBinding == nil)
            #expect(steady.liveActivityStart == nil)
            #expect(steady.relayConsent?.granted == true)
            #expect(steady.pushKey == .key(RelayPushKey(publicKey: "pk")))
            #expect(steady.medicationDelivery == .delivery(.client))

            let withdrawal = DeviceRegistrationPushFields(
                pushKey: .withdrawn,
                relayConsent: RelayConsentRecord(granted: false, textVersion: "v1")
            )
            #expect(withdrawal.afterAcceptance.isEmpty)
        }

        @Test("update path: a record kept by 323 (no steady key) still decodes and dedups as before")
        func legacySentRecord() throws {
            let state = NotificationService.RegistrationState(
                tokenHex: "ab",
                env: .production,
                liveActivityPushToken: nil,
                pushFingerprint: "md=client;pk=pk;rc=true:v1;rb=-;la=///"
            )
            let fingerprint = NotificationService.fingerprint(state, owner: "usr")
            let legacy = #"{"fingerprint":"\#(fingerprint)","sentAt":0}"#
            let decoded = try JSONDecoder().decode(NotificationService.SentRegistration.self, from: Data(legacy.utf8))
            #expect(decoded.steadyFingerprint == nil)
            let now = Date(timeIntervalSinceReferenceDate: 3600)
            #expect(NotificationService.registrationIsCurrent(state, owner: "usr", sent: decoded, now: now))
            var other = state
            other.pushFingerprint = "md=client;pk=pk;rc=true:v1;rb=b4;la=///"
            #expect(!NotificationService.registrationIsCurrent(other, owner: "usr", sent: decoded, now: now))
        }
    }
#endif
