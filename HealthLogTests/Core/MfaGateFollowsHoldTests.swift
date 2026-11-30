#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Synchronization
    import Testing

    /// **The gate and the hold are one state.** The client's hold is the
    /// truth; the gate store mirrors it. Review finding: `refresh()` took the
    /// gate down on a `/me` that named no duty (or a `state` nobody knew)
    /// while the hold stood. The shell opened, every request failed on the
    /// device, refresh and outbox stood still, and no "Erneut prüfen" was
    /// left to ask again.
    ///
    /// Every transition is walked here against the live client, and each ends
    /// on the same check: the gate says what the hold says.
    @Suite("Server 1.50: the second-factor gate follows the hold", .serialized, .mockURLSession)
    @MainActor
    struct MfaGateFollowsHoldTests {
        private typealias Hold = MfaEnrollmentHoldTests

        private static func me(state: String) -> String {
            #"{"data":{"id":"usr_1","mfaEnrollment":{"state":"\#(state)","dueAt":"2099-12-20T10:00:00.000Z"}},"error":null}"#
        }

        /// What `/me` answers; everything else is refused until `lifted`.
        private final class Server: Sendable {
            private let state = Mutex<(me: String?, lifted: Bool)>((nil, false))

            /// `nil`: `/me` fails on the wire.
            var me: String? {
                get { state.withLock { $0.me } }
                set { state.withLock { $0.me = newValue } }
            }

            var lifted: Bool {
                get { state.withLock { $0.lifted } }
                set { state.withLock { $0.lifted = newValue } }
            }

            func install(wire: RVWire) {
                MockURLProtocol.install { req in
                    wire.record(req)
                    let path = req.url?.path ?? ""
                    if path == Hold.mePath {
                        guard let body = self.me else { throw URLError(.networkConnectionLost) }
                        return RVServer.reply(req, 200, body)
                    }
                    if path == RVServer.refreshPath {
                        return self.lifted ? try RVServer.rotated(req) : Hold.refused(req)
                    }
                    return self.lifted ? RVServer.reply(req, 200, #"{"data":{},"error":null}"#) : Hold.refused(req)
                }
            }
        }

        private struct World {
            let session: RVSession
            let wire: RVWire
            let server: Server
            let store: MfaEnrollmentGateStore
        }

        /// A signed-in session the server has just refused: hold up, gate up.
        private func refusedWorld(me: String) async throws -> World {
            let session = try await RVSession.signedIn()
            let wire = RVWire()
            let server = Server()
            server.me = me
            server.install(wire: wire)
            let store = MfaEnrollmentGateStore(repo: MfaEnrollmentRepository(api: session.api), hold: .live(session.api))
            await session.api.setMfaEnrollmentHandler { @Sendable [weak store] in
                await store?.syncWithHold()
            }
            await #expect(throws: HLError.mfaEnrollmentRequired) { try await read(session) }
            try await waitUntil { store.isEnforcedByServer }
            #expect(await session.api.isMfaEnrollmentHeld)
            return World(session: session, wire: wire, server: server, store: store)
        }

        private func read(_ session: RVSession) async throws {
            let request: APIRequest<EmptyPayload> = .get(Hold.protectedPath)
            try await session.api.sendVoid(request)
        }

        private func waitUntil(_ condition: @MainActor () async -> Bool) async throws {
            for _ in 0 ..< 100 {
                if await condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        /// The one invariant: the gate says what the hold says.
        private func expectUnity(_ world: World, held: Bool, _ comment: Comment) async {
            let isHeld = await world.session.api.isMfaEnrollmentHeld
            #expect(isHeld == held, comment)
            #expect(world.store.isEnforcedByServer == isHeld, "gate and hold never part ways")
            #expect(MfaEnrollmentGateStore.shouldGate(
                hasLoaded: world.store.hasLoaded,
                isEnforcedByServer: world.store.isEnforcedByServer
            ) == held)
        }

        // MARK: - 403, then what /me says

        @Test("403, then /me with a state this build does not know: gate and hold both stand, and the re-check is there")
        func unknownStateLowersNothing() async throws {
            let world = try await refusedWorld(me: Self.me(state: "confined"))

            await world.store.refresh()
            await expectUnity(world, held: true, "an unknown state is no answer")
            #expect(world.store.isRequired)

            // The way out the finding missed: the gate is up, so it can be asked again.
            #expect(await world.store.recheck(userInitiated: true) == false)
            #expect(world.store.recheckFoundNoFactor)
            await expectUnity(world, held: true, "the re-check found nothing new")

            // Nothing left the device meanwhile but the account reads.
            #expect(world.wire.all.count(where: { $0.path == Hold.protectedPath }) == 1)

            // The person enrols; the server now says so in words this build knows.
            world.server.lifted = true
            world.server.me = Hold.meNone
            #expect(await world.store.recheck(userInitiated: true))
            await expectUnity(world, held: false, "a known answer lifts both")
            try await read(world.session)
        }

        @Test("403, then /me with an mfaEnrollment that is no object: nothing falls")
        func unreadableShapeLowersNothing() async throws {
            let world = try await refusedWorld(me: #"{"data":{"id":"usr_1","mfaEnrollment":true},"error":null}"#)
            await world.store.refresh()
            await expectUnity(world, held: true, "an unreadable answer is no answer")
        }

        @Test("403, then /me fails on the wire: nothing falls")
        func failedReadLowersNothing() async throws {
            let world = try await refusedWorld(me: Hold.meRequired)
            world.server.me = nil
            await world.store.refresh()
            #expect(world.store.error != nil)
            await expectUnity(world, held: true, "no answer at all")
            #expect(await world.store.recheck() == false)
            await expectUnity(world, held: true, "a failed re-check holds as before")
        }

        @Test("403, then /me says required: both stand")
        func requiredKeepsBoth() async throws {
            let world = try await refusedWorld(me: Hold.meRequired)
            await world.store.refresh()
            await expectUnity(world, held: true, "required lowers nothing")
            #expect(world.store.requiredSinceDueAt != nil)
        }

        @Test("403, then a plain /me read says none or grace: the gate comes down and the hold with it", arguments: ["none", "grace"])
        func noDutyReleasesBoth(state: String) async throws {
            let world = try await refusedWorld(me: Hold.meRequired)
            world.server.lifted = true
            world.server.me = Self.me(state: state)
            await world.session.api.invalidateAuthMeSnapshot()

            // Not the re-check: the read every authentication tick does.
            await world.store.refresh()

            await expectUnity(world, held: false, "the gate fell, so the hold fell")
            #expect(!world.store.isRequired)
            try await read(world.session)
            #expect(world.wire.all.count(where: { $0.path == Hold.protectedPath }) == 2, "requests leave the device again")
        }

        @Test("a server that says none and still refuses raises both again, and the gate hears of it")
        func wrongAllClearRaisesAgain() async throws {
            let world = try await refusedWorld(me: Hold.meRequired)
            world.server.me = Hold.meNone
            await world.session.api.invalidateAuthMeSnapshot()
            await world.store.refresh()
            await expectUnity(world, held: false, "the server said none")

            await #expect(throws: HLError.mfaEnrollmentRequired) { try await read(world.session) }
            try await waitUntil { world.store.isEnforcedByServer }
            await expectUnity(world, held: true, "a second raise is told like the first")
        }

        // MARK: - /me without a refusal

        @Test("/me alone never raises anything, whatever it says", arguments: ["none", "grace", "required", "confined"])
        func readAloneRaisesNothing(state: String) async throws {
            let session = try await RVSession.signedIn()
            let server = Server()
            server.me = Self.me(state: state)
            server.lifted = true
            server.install(wire: RVWire())
            let store = MfaEnrollmentGateStore(repo: MfaEnrollmentRepository(api: session.api), hold: .live(session.api))
            await store.refresh()
            #expect(store.hasLoaded)
            #expect(!store.isEnforcedByServer)
            #expect(await !session.api.isMfaEnrollmentHeld)
            #expect(store.isRequired == (state == "required"))
            #expect((store.graceDueAt != nil) == (state == "grace"))
        }

        @Test("the repository tells an unknown state from none, and a 1.49 body still falls back to the hint cookie")
        func repositoryReadsUnknown() async throws {
            func reading(_ json: String) -> MfaEnrollmentReading? {
                MfaEnrollmentRepository.projection(from: Data(json.utf8))?.reading
            }
            #expect(reading(Self.me(state: "confined"))?.status == .unknown)
            #expect(reading(#"{"data":{"mfaEnrollment":{}}}"#)?.status == .unknown, "an object without a state")
            #expect(reading(#"{"data":{"mfaEnrollment":true}}"#)?.status == .unknown)
            #expect(reading(#"{"data":{"mfaEnrollment":null}}"#) == nil, "null is absent: server 1.49")
            #expect(reading(#"{"data":{}}"#) == nil, "server 1.49: the cookie answers")
            #expect(reading(Hold.meNone)?.status == MfaEnrollmentStatus.none)
            #expect(!MfaEnrollmentStatus.unknown.isRequired)

            let session = try await RVSession.signedIn()
            let server = Server()
            server.me = Self.me(state: "confined")
            server.install(wire: RVWire())
            #expect(try await MfaEnrollmentRepository(api: session.api).fetchEnrollment() == .unknown)
        }

        // MARK: - The session ends or changes

        @Test("sign-out releases the hold itself, even while the credential is still stored")
        func logoutReleases() async throws {
            let world = try await refusedWorld(me: Hold.meRequired)
            world.store.clearOnLogout()
            #expect(!world.store.isEnforcedByServer)
            #expect(!world.store.hasLoaded)
            try await waitUntil { await !world.session.api.isMfaEnrollmentHeld }
            await expectUnity(world, held: false, "the gate fell, so the hold fell")
        }

        @Test("a new sign-in ends the hold, and the next read brings the gate down with it")
        func newSignInReleases() async throws {
            let world = try await refusedWorld(me: Hold.meRequired)
            // Another sign-in on the same device: new credentials, no sign-out in between.
            try world.session.keychain.setString("refresh-next", forKey: KeychainKey.refreshToken)
            try world.session.keychain.setString(RVSession.newBearer, forKey: KeychainKey.authToken)
            #expect(await !world.session.api.isMfaEnrollmentHeld, "the hold belonged to the old session")

            world.server.lifted = true
            await world.session.api.invalidateAuthMeSnapshot()
            await world.store.refresh() // the authentication tick
            await expectUnity(world, held: false, "the gate follows the hold")
            #expect(world.store.isRequired, "/me still says required: the notice, not the gate")
            #expect(MfaEnrollmentGateStore.showsRequiredNotice(
                hasLoaded: world.store.hasLoaded,
                isRequired: world.store.isRequired,
                isEnforcedByServer: world.store.isEnforcedByServer
            ))
        }

        // MARK: - No raise goes unheard

        @Test("a hold raised before the gate was wired is told as soon as it is")
        func lateHandlerHearsOfTheHold() async throws {
            let session = try await RVSession.signedIn()
            let server = Server()
            server.me = Hold.meRequired
            server.install(wire: RVWire())
            await #expect(throws: HLError.mfaEnrollmentRequired) { try await read(session) }
            #expect(await session.api.isMfaEnrollmentHeld)

            let store = MfaEnrollmentGateStore(repo: MfaEnrollmentRepository(api: session.api), hold: .live(session.api))
            #expect(!store.isEnforcedByServer)
            await session.api.setMfaEnrollmentHandler { @Sendable [weak store] in
                await store?.syncWithHold()
            }
            try await waitUntil { store.isEnforcedByServer }
            #expect(store.isEnforcedByServer)
            #expect(store.hasLoaded, "a standing hold is a resolved requirement")
        }

        @Test("without a hold of its own the gate never claims one")
        func noHoldNoGate() async throws {
            let session = try await RVSession.signedIn()
            let store = MfaEnrollmentGateStore(repo: MfaEnrollmentRepository(api: session.api))
            await store.syncWithHold()
            #expect(!store.isEnforcedByServer)
        }
    }

#endif
