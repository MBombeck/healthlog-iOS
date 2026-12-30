// The sign-in screen's address step is a server switch when the server changes.
//
// `ServerURLStep.persistAndContinue` used to write the new address and reload
// the environment, nothing else. The previous server's tokens, user id and
// outbox stayed; `APIClient.setEnvironment` refused the live swap because a
// token was present, and the next cold launch sent the old bearer to the new
// server. `AppContainer.adoptServerAddressFromSignIn(_:)` now runs the
// complete `switchServer(to:)` teardown for a different origin and keeps the
// plain write for the same origin, so re-confirming the address costs nothing.

// swiftlint:disable force_unwrapping

#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    @MainActor
    @Suite("Sign-in address step switches the server", .serialized)
    struct SignInServerSwitchTests {
        private static let serverA = URL(string: "https://a.healthlog.local")!
        private static let serverB = URL(string: "https://b.healthlog.local")!
        private static let serverAMixedCase = URL(string: "https://A.healthlog.local")!

        private func makeContainer(keychain: KeychainStoring, baseURL: URL?) -> AppContainer {
            AppContainer(
                environment: AppEnvironment(
                    baseURL: baseURL,
                    bundleID: "dev.healthlog.app.tests",
                    appVersion: "0.0.0-test",
                    buildNumber: "0"
                ),
                keychain: keychain,
                passkey: TestPasskeyService(),
                healthKit: MockHealthKitWriter()
            )
        }

        /// A signed-out device that still holds server A's account state:
        /// the shape the sign-in screen left behind.
        private func seedServerAState(_ keychain: KeychainStoring) throws {
            try AppEnvironment.setCustomBaseURL(Self.serverA, keychain: keychain)
            try keychain.setString("bearer-of-a", forKey: KeychainKey.authToken)
            try keychain.setString("refresh-of-a", forKey: KeychainKey.refreshToken)
            try keychain.setString("owner-a", forKey: KeychainKey.userID)
            try keychain.setString("owner-a", forKey: KeychainKey.lastSessionUserID)
            try keychain.setString(
                CredentialHostBinding.fingerprint(of: Self.serverA)!,
                forKey: KeychainKey.credentialHostFingerprint
            )
        }

        @Test("Anderer Server: Zugangsdaten und Outbox des alten Servers sind weg")
        func differentServerRunsTheSwitch() async throws {
            let keychain = InMemoryKeychain()
            try seedServerAState(keychain)
            let container = makeContainer(keychain: keychain, baseURL: Self.serverA)
            container.authStore.setPhaseForTesting(.unauthenticated)

            try await container.adoptServerAddressFromSignIn(Self.serverB)

            #expect(container.environment.baseURL == Self.serverB)
            #expect(AppEnvironment.currentBaseURL(keychain: keychain) == Self.serverB)
            for key in [
                KeychainKey.authToken,
                KeychainKey.refreshToken,
                KeychainKey.userID,
                KeychainKey.credentialHostFingerprint,
                // `clearsOutbox`: the outbox owner hint goes with the rows.
                KeychainKey.lastSessionUserID
            ] {
                #expect(keychain.getString(forKey: key) == nil, "\(key) survived the server switch")
            }
            #expect(container.authStore.phase == .unauthenticated)
        }

        @Test("N3: der Serverwechsel löscht die Zugangsdaten über die Refresh-Sperre")
        func switchAdvancesTheRefreshBoundary() async throws {
            let keychain = InMemoryKeychain()
            try seedServerAState(keychain)
            let container = makeContainer(keychain: keychain, baseURL: Self.serverA)
            container.authStore.setPhaseForTesting(.unauthenticated)
            let before = await container.auth.credentialPersistenceGeneration

            try await container.adoptServerAddressFromSignIn(Self.serverB)

            // A refresh that captured the old generation is discarded on resume
            // instead of writing the old server's token pair back.
            #expect(await container.auth.credentialPersistenceGeneration != before)
            #expect(keychain.getString(forKey: KeychainKey.refreshToken) == nil)
            #expect(keychain.getString(forKey: KeychainKey.lastSessionUserID) == nil)
        }

        @Test("Gleicher Server: nichts wird verworfen")
        func sameServerKeepsState() async throws {
            let keychain = InMemoryKeychain()
            try seedServerAState(keychain)
            let container = makeContainer(keychain: keychain, baseURL: Self.serverA)

            try await container.adoptServerAddressFromSignIn(Self.serverAMixedCase)

            #expect(keychain.getString(forKey: KeychainKey.authToken) == "bearer-of-a")
            #expect(keychain.getString(forKey: KeychainKey.userID) == "owner-a")
            #expect(keychain.getString(forKey: KeychainKey.lastSessionUserID) == "owner-a")
        }

        @Test("Ersteinrichtung ohne gespeicherten Zustand schreibt nur die Adresse")
        func firstSetupWritesAddress() async throws {
            let keychain = InMemoryKeychain()
            let container = makeContainer(keychain: keychain, baseURL: nil)

            try await container.adoptServerAddressFromSignIn(Self.serverB)

            #expect(container.environment.baseURL == Self.serverB)
            #expect(AppEnvironment.currentBaseURL(keychain: keychain) == Self.serverB)
        }

        /// The address was read once, when the container was built: none on a
        /// fresh install, so "Connect" did nothing until the next start, and
        /// the previous server's after a change.
        @Test("WHOOP öffnet seine Seite auf dem Server, der jetzt gilt")
        func whoopFollowsTheServerInUse() async throws {
            let keychain = InMemoryKeychain()
            let container = makeContainer(keychain: keychain, baseURL: nil)
            container.authStore.setPhaseForTesting(.unauthenticated)
            #expect(container.whoopIntegrationStore.connectURL == nil)

            try await container.adoptServerAddressFromSignIn(Self.serverA)
            #expect(container.whoopIntegrationStore.connectURL?.absoluteString == "https://a.healthlog.local/api/whoop/connect")

            try await container.switchServer(to: Self.serverB)
            #expect(container.whoopIntegrationStore.connectURL?.absoluteString == "https://b.healthlog.local/api/whoop/connect")
        }
    }

#endif
