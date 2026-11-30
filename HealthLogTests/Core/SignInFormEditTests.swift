// swiftlint:disable force_unwrapping

#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// **Beta 328, sign-in form.** The refusal of the last attempt stood while
    /// the person filled the fields in again, and an open keyboard hid the
    /// sign-in button. A change to a field now takes the refusal away, and a
    /// field taking focus scrolls the button above the keyboard.
    @MainActor
    @Suite("Sign-in form: editing after a refusal", .serialized, .mockURLSession)
    struct SignInFormEditTests {
        private func makeStore() -> AuthStore {
            let env = AppEnvironment(
                baseURL: URL(string: "https://test.healthlog.local")!,
                bundleID: "dev.healthlog.app",
                appVersion: "0.1.0",
                buildNumber: "1"
            )
            let keychain = InMemoryKeychain()
            let api = APIClient(environment: env, keychain: keychain, sessionConfiguration: .mock())
            let service = AuthService(api: api, keychain: keychain, passkey: StubPasskeyServiceForKonto())
            return AuthStore(auth: service, keychain: keychain)
        }

        @MainActor
        @Test("a refused sign-in shows its error until a field changes, then it goes")
        func editClearsRefusal() async {
            let store = makeStore()
            MockURLProtocol.install { req in
                (
                    HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"data":null,"error":"Invalid credentials"}"#.utf8)
                )
            }
            await store.login(email: "u@e.co", password: "wrong")
            #expect(store.lastError != nil)
            store.clearErrorOnEdit()
            #expect(store.lastError == nil)
            // Nothing to clear: stays quiet.
            store.clearErrorOnEdit()
            #expect(store.lastError == nil)
        }

        private nonisolated static func source(_ relativePath: String, file: String = #filePath) throws -> String {
            let root = URL(fileURLWithPath: file)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
        }

        @Test("the form clears the refusal on every field change and keeps the button above the keyboard")
        func formWiring() throws {
            let step = try Self.source("HealthLog/Screens/Onboarding/ServerAuthStep.swift")
            #expect(step.contains(".onChange(of: email) { _, _ in authStore.clearErrorOnEdit() }"))
            #expect(step.contains(".onChange(of: password) { _, _ in authStore.clearErrorOnEdit() }"))
            #expect(step.contains("proxy.scrollTo(Self.signInAnchor, anchor: .bottom)"))
            #expect(step.contains(".id(Self.signInAnchor)"))
            #expect(step.contains(".scrollDismissesKeyboard(.interactively)"))
        }
    }

#endif
