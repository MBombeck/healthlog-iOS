// swiftlint:disable force_unwrapping

// App-target symbols (`AppContainer`, `RootView`) aren't in the SPM library;
// skip under the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Security
    import Synchronization
    import Testing

    /// A Keychain before the first unlock after a restart: it answers nothing
    /// until it is opened.
    private final class SealableKeychain: KeychainStoring, Sendable {
        private let inner = InMemoryKeychain()
        private let isSealed = Mutex(true)

        func open() {
            isSealed.withLock { $0 = false }
        }

        /// What was stored before the restart.
        func seed(_ value: String, forKey key: String) throws {
            try inner.setString(value, forKey: key)
        }

        private var answers: Bool {
            isSealed.withLock { !$0 }
        }

        func setString(_ value: String, forKey key: String) throws {
            try inner.setString(value, forKey: key)
        }

        func getString(forKey key: String) -> String? {
            answers ? inner.getString(forKey: key) : nil
        }

        func setData(_ data: Data, forKey key: String) throws {
            try inner.setData(data, forKey: key)
        }

        func getData(forKey key: String) -> Data? {
            answers ? inner.getData(forKey: key) : nil
        }

        func remove(forKey key: String) throws {
            try inner.remove(forKey: key)
        }

        func removeAll() throws {
            try inner.removeAll()
        }

        func readData(forKey key: String) -> KeychainRead {
            answers ? inner.readData(forKey: key) : .unavailable(errSecInteractionNotAllowed)
        }
    }

    /// **An address that could not be read is not a missing address.**
    ///
    /// iOS starts the app for a delivery or a background task also before the
    /// first unlock after a restart. The address was read once, came back
    /// empty from the sealed Keychain, and stayed empty for the life of that
    /// process: the app asked for the server address, and confirming the very
    /// same one counted as a server change that emptied the outbox.
    @MainActor
    @Suite("Start before the first unlock", .serialized, .mockURLSession)
    struct SealedLaunchAddressTests {
        private static let server = URL(string: "https://home.healthlog.local")!
        private static let otherServer = URL(string: "https://other.healthlog.local")!
        private static let user = User(id: "owner-a", email: nil, username: nil, displayName: nil, createdAt: .now)

        private static func sealedKeychain() throws -> SealableKeychain {
            let keychain = SealableKeychain()
            try keychain.seed(server.absoluteString, forKey: KeychainKey.serverURL)
            try keychain.seed("bearer-a", forKey: KeychainKey.authToken)
            try keychain.seed("owner-a", forKey: KeychainKey.userID)
            return keychain
        }

        /// The container exactly as `HealthLogApp.init` builds it.
        private static func makeContainer(_ keychain: KeychainStoring) -> AppContainer {
            AppContainer(
                environment: AppEnvironment.resolve(keychain: keychain),
                keychain: keychain,
                passkey: TestPasskeyService(),
                healthKit: MockHealthKitWriter(),
                apiSessionConfiguration: .mock()
            )
        }

        private static func asksForAddress(_ container: AppContainer) -> Bool {
            RootView.needsServerAddressGate(
                phase: .authenticated(user),
                hasServerAddress: container.backendAvailability.hasServerAddress
            )
        }

        private static func requestAddress(_ container: AppContainer) async -> URL? {
            await (container.api as? APIClient)?.environment.baseURL
        }

        // MARK: Not readable is not missing

        @Test("a sealed Keychain never asks for the address, a missing one still does")
        func sealedIsNotMissing() throws {
            let sealed = try Self.makeContainer(Self.sealedKeychain())
            #expect(sealed.environment.baseURL == nil)
            #expect(sealed.environment.isAddressSealed)
            #expect(!Self.asksForAddress(sealed), "the address is there, it could not be read")

            let empty = Self.makeContainer(InMemoryKeychain())
            #expect(!empty.environment.isAddressSealed)
            #expect(Self.asksForAddress(empty), "nothing is stored: the question stands")
        }

        // MARK: Read again once the Keychain opens

        @Test("after the unlock the address is there before the launch step runs again")
        func addressComesBeforeTheLaunchStep() async throws {
            let keychain = try Self.sealedKeychain()
            let container = Self.makeContainer(keychain)
            let (signal, unlock) = AsyncStream<Void>.makeStream()
            var addressAtLaunchStep: URL?

            // A signal the Keychain does not follow yet, then the real one.
            unlock.yield()
            let retry = Task {
                await LaunchSessionActivation.retryWhenProtectedDataArrives(
                    signal,
                    authStore: container.authStore,
                    readServer: {
                        let isReadable = await container.resolveSealedEnvironment()
                        if !isReadable {
                            keychain.open()
                            unlock.yield()
                        }
                        return isReadable
                    },
                    run: {
                        addressAtLaunchStep = container.environment.baseURL
                        return LaunchSessionActivation.Outcome(sessionAdmitted: true)
                    }
                )
            }

            #expect(await retry.value?.sessionAdmitted == true)
            #expect(addressAtLaunchStep == Self.server)
            #expect(await Self.requestAddress(container) == Self.server, "the client sends to it too")
            #expect(!container.environment.isAddressSealed)
        }

        @Test("a scene that signed in first does not leave the address behind")
        func addressFollowsAnAlreadyResolvedSession() async throws {
            let keychain = try Self.sealedKeychain()
            let container = Self.makeContainer(keychain)
            keychain.open()
            container.authStore.setPhaseForTesting(.authenticated(Self.user))
            let (signal, unlock) = AsyncStream<Void>.makeStream()
            unlock.yield()

            let outcome = await LaunchSessionActivation.retryWhenProtectedDataArrives(
                signal,
                authStore: container.authStore,
                readServer: { await container.resolveSealedEnvironment() },
                run: { LaunchSessionActivation.Outcome() }
            )

            #expect(outcome == nil, "the session is resolved, the launch step has nothing to do")
            #expect(container.environment.baseURL == Self.server)
            #expect(await Self.requestAddress(container) == Self.server)
        }

        // MARK: The same server is no server change

        /// What a signed-in device holds, without an address in use.
        private static func seedSession(_ keychain: InMemoryKeychain, issuer: URL?) throws {
            try keychain.setString("bearer-a", forKey: KeychainKey.authToken)
            try keychain.setString("refresh-a", forKey: KeychainKey.refreshToken)
            try keychain.setString("owner-a", forKey: KeychainKey.userID)
            try keychain.setString("owner-a", forKey: KeychainKey.lastSessionUserID)
            try keychain.setData(Data(repeating: 0xA1, count: 32), forKey: KeychainKey.outboxPayloadKey)
            if let issuer {
                try keychain.setString(
                    CredentialHostBinding.fingerprint(of: issuer)!,
                    forKey: KeychainKey.credentialHostFingerprint
                )
            }
        }

        private static func holdsEverything(_ keychain: InMemoryKeychain) -> Bool {
            // `outboxPayloadKey` and `lastSessionUserID` go with the outbox rows.
            [KeychainKey.authToken, KeychainKey.refreshToken, KeychainKey.userID, KeychainKey.lastSessionUserID]
                .allSatisfy { keychain.getString(forKey: $0) != nil }
                && keychain.getData(forKey: KeychainKey.outboxPayloadKey) != nil
        }

        @Test("confirming the stored address keeps the session and the outbox")
        func storedAddressIsNoServerChange() async throws {
            let keychain = InMemoryKeychain()
            try Self.seedSession(keychain, issuer: nil)
            // In use: none (the process read nothing). Stored: this server.
            let container = Self.makeContainer(keychain)
            try AppEnvironment.setCustomBaseURL(Self.server, keychain: keychain)

            try await container.adoptServerAddressFromSignIn(Self.server)

            #expect(Self.holdsEverything(keychain))
            #expect(container.environment.baseURL == Self.server)
        }

        @Test("without any stored address the origin that issued the session decides", arguments: [true, false])
        func issuerDecides(sameServer: Bool) async throws {
            let keychain = InMemoryKeychain()
            try Self.seedSession(keychain, issuer: Self.server)
            let container = Self.makeContainer(keychain)
            #expect(container.environment.lacksServerAddress)

            let typed = sameServer ? Self.server : Self.otherServer
            try await container.adoptServerAddressFromSignIn(typed)

            #expect(container.environment.baseURL == typed)
            #expect(Self.holdsEverything(keychain) == sameServer)
            if !sameServer {
                #expect(keychain.getString(forKey: KeychainKey.authToken) == nil, "another server gets nothing of the old one")
                #expect(keychain.getData(forKey: KeychainKey.outboxPayloadKey) == nil)
            }
        }
    }

#endif

// swiftlint:enable force_unwrapping
