#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// #199 (26.11. 06:22 and 08:54): `/api/auth/me` publishes
    /// `mfaEnrollment.openPaths`. When present, the client's hold lets exactly
    /// those routes through instead of its built-in list, which stays as the
    /// fallback. The hold still rises only on a real 403, and signing out,
    /// the refresh revoke and `DELETE /api/devices/{id}` always go through.
    extension MfaEnrollmentHoldTests {
        static let serverList: [MfaOpenPath] = [
            MfaOpenPath(path: "/api/auth/me"),
            MfaOpenPath(path: "/api/auth/logout"),
            MfaOpenPath(path: "/api/auth/me/mfa"),
            MfaOpenPath(path: "/api/auth/me/mfa/", isPrefix: true),
            MfaOpenPath(path: "/api/devices/", isPrefix: true, methods: ["delete"]),
            MfaOpenPath(path: "/api/version"),
            MfaOpenPath(path: "/api/profile/export", methods: ["GET"])
        ]

        @Test("openPaths are read from /me leniently; a 1.50 answer without them has none")
        func readsOpenPaths() throws {
            let body = #"""
            {"data":{"mfaEnrollment":{"state":"required","dueAt":"2026-11-20T10:00:00.000Z","openPaths":[
              {"path":"/api/auth/me","match":"exact","methods":null},
              {"path":"/api/devices/","match":"prefix","methods":["DELETE"]},
              {"path":"https://elsewhere/api/x","match":"prefix","methods":null},
              {"match":"exact"},
              42
            ]}},"error":null}
            """#
            let reading = try #require(MfaEnrollmentRepository.projection(from: Data(body.utf8))?.reading)
            #expect(reading.openPaths == [
                MfaOpenPath(path: "/api/auth/me"),
                MfaOpenPath(path: "/api/devices/", isPrefix: true, methods: ["DELETE"])
            ])
            let without = try #require(MfaEnrollmentRepository.projection(from: Data(Self.meRequired.utf8))?.reading)
            #expect(without.openPaths == nil)
            let odd = #"{"data":{"mfaEnrollment":{"state":"none","openPaths":"all"}}}"#
            #expect(try #require(MfaEnrollmentRepository.projection(from: Data(odd.utf8))?.reading).openPaths == nil)
        }

        @Test("with the server's list, the list decides: exact, prefix and methods")
        func serverListDecides() {
            func passes(_ path: String, _ method: HTTPMethod = .get) -> Bool {
                APIClient.passesMfaEnrollmentHold(path: path, method: method, openPaths: Self.serverList)
            }
            #expect(passes("/api/profile/export"), "a route only the server's list names")
            #expect(!passes("/api/profile/export", .post), "a method the entry does not name")
            #expect(passes("/api/auth/me/mfa/totp/setup", .post))
            #expect(!passes("/api/auth/passkeys"), "built-in, but not on the server's list")
            #expect(!passes("/api/health"), "built-in, but not on the server's list")
            #expect(!passes("/api/measurements"))
            #expect(!passes("/api/devices/dev_1"), "prefix with DELETE only")
            #expect(passes("/healthlog/api/version"), "a server under a sub-path")
        }

        @Test("without the server's list, the built-in list holds as before")
        func builtInFallback() {
            #expect(APIClient.passesMfaEnrollmentHold(path: "/api/auth/passkeys", openPaths: nil))
            #expect(APIClient.passesMfaEnrollmentHold(path: "/api/health", openPaths: nil))
            #expect(!APIClient.passesMfaEnrollmentHold(path: "/api/profile/export", openPaths: nil))
            #expect(!APIClient.passesMfaEnrollmentHold(path: "/api/devices", method: .delete, openPaths: nil))
        }

        @Test("sign-out, the refresh revoke, DELETE of a device row and the account read always pass")
        func waysOutAlwaysPass() throws {
            let revoke = try JSONEncoder().encode(["refreshToken": "r", "revoke": "x"]) // not a boolean
            let realRevoke = Data(#"{"refreshToken":"r","revoke":true}"#.utf8)
            for list in [nil, [MfaOpenPath(path: "/api/version")]] as [[MfaOpenPath]?] {
                #expect(APIClient.passesMfaEnrollmentHold(path: "/api/auth/logout", method: .post, openPaths: list))
                #expect(APIClient.passesMfaEnrollmentHold(path: "/api/auth/me", openPaths: list))
                #expect(APIClient.passesMfaEnrollmentHold(path: "/api/devices/dev_1", method: .delete, openPaths: list))
                #expect(APIClient.passesMfaEnrollmentHold(
                    path: "/api/auth/refresh", method: .post, body: realRevoke, openPaths: list
                ))
                #expect(!APIClient.passesMfaEnrollmentHold(
                    path: "/api/auth/refresh", method: .post, body: revoke, openPaths: list
                ))
                #expect(!APIClient.passesMfaEnrollmentHold(path: "/api/auth/refresh", method: .post, openPaths: list))
                #expect(!APIClient.passesMfaEnrollmentHold(path: "/api/devices/dev_1", method: .get, openPaths: list))
                #expect(APIClient.passesMfaEnrollmentHold(path: "/api/auth/login", method: .post, openPaths: list))
            }
        }

        @Test("the list alone holds nothing: only a real 403 raises the hold", .mockURLSession)
        func listAloneHoldsNothing() async throws {
            let session = try await RVSession.signedIn()
            let wire = RVWire()
            Self.install(wire: wire, enrolled: MfaFactorFlag())
            await session.api.setMfaEnrollmentOpenPaths(Self.serverList)
            #expect(await !session.api.isMfaEnrollmentHeld)
            // The route is not on the list, yet it goes out: no hold without a refusal.
            await #expect(throws: HLError.mfaEnrollmentRequired) { try await self.readPath(session, Self.protectedPath) }
            #expect(wire.all.count(where: { $0.path == Self.protectedPath }) == 1)
            #expect(await session.api.isMfaEnrollmentHeld)
        }

        @Test("while held, a route on the server's list goes out and DELETE of the device row too", .mockURLSession)
        func heldSessionUsesServerList() async throws {
            let session = try await RVSession.signedIn()
            let wire = RVWire()
            Self.install(wire: wire, enrolled: MfaFactorFlag())
            await session.api.setMfaEnrollmentOpenPaths(Self.serverList)
            await #expect(throws: HLError.mfaEnrollmentRequired) { try await self.readPath(session, Self.protectedPath) }
            let before = wire.all.count

            // Off the list: refused on the device.
            await #expect(throws: HLError.mfaEnrollmentRequired) { try await self.readPath(session, "/api/auth/passkeys") }
            #expect(wire.all.count == before)
            // On the list: goes to the server (which refuses it here, the stub knows no such route).
            await #expect(throws: HLError.mfaEnrollmentRequired) { try await self.readPath(session, "/api/profile/export") }
            #expect(wire.all.count == before + 1)
            // The device row is deleted on the way out.
            let delete = APIRequest<EmptyPayload>(method: .delete, path: "/api/devices/dev_1")
            _ = try? await session.api.sendVoid(delete)
            #expect(wire.all.last?.path == "/api/devices/dev_1")

            // A /me read without the list brings the built-in one back.
            await session.api.setMfaEnrollmentOpenPaths(nil)
            let countBefore = wire.all.count
            _ = try? await readPath(session, "/api/auth/passkeys")
            #expect(wire.all.count == countBefore + 1)
        }

        @Test("the gate store hands the /me list to the hold on every read", .mockURLSession)
        @MainActor
        func gateStoreAdoptsList() async throws {
            let session = try await RVSession.signedIn()
            let body = #"""
            {"data":{"id":"usr_1","mfaEnrollment":{"state":"grace","dueAt":"2026-12-20T10:00:00.000Z",
              "openPaths":[{"path":"/api/profile/export","match":"exact","methods":["GET"]}]}},"error":null}
            """#
            MockURLProtocol.install { req in RVServer.reply(req, 200, body) }
            let adopted = OpenPathsBox()
            let store = MfaEnrollmentGateStore(
                repo: MfaEnrollmentRepository(api: session.api),
                hold: MfaEnrollmentHoldControl(engage: {}, release: {}, adoptOpenPaths: { adopted.set($0) })
            )
            await store.refresh()
            #expect(adopted.value == [MfaOpenPath(path: "/api/profile/export", methods: ["GET"])])
        }

        private func readPath(_ session: RVSession, _ path: String) async throws {
            let request: APIRequest<EmptyPayload> = .get(path)
            try await session.api.sendVoid(request)
        }
    }

    final class OpenPathsBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [MfaOpenPath]?

        var value: [MfaOpenPath]? {
            lock.withLock { stored }
        }

        func set(_ next: [MfaOpenPath]?) {
            lock.withLock { stored = next }
        }
    }

#endif
