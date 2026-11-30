import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// **The one-time account language backfill.**
///
/// The server words reference-line labels and notification texts in the
/// account language and falls back to English when the account has none. The
/// app fills an EMPTY account language with the language chosen on this
/// device, once, over `PUT /api/auth/me/locale`. Runs over the real
/// `APIClient` and `MockURLProtocol`; the router is stateful, so a second load
/// reads what the first one wrote, like an existing installation after the
/// update.
@MainActor
@Suite("SettingsStore account language backfill", .serialized, .mockURLSession)
struct SettingsStoreAccountLanguageTests {
    private func makeClient() -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            cfAccessClientID: nil,
            cfAccessClientToken: nil,
            bundleID: "dev.healthlog.app",
            appVersion: "0.1.0",
            buildNumber: "1"
        )
        return APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
    }

    private func makeStore(defaults: UserDefaults) -> SettingsStore {
        SettingsStore(repo: SettingsRepository(api: makeClient()), defaults: defaults)
    }

    private func makeDefaults() -> UserDefaults {
        let defaults = UserDefaults(suiteName: "SettingsStoreAccountLanguageTests.\(UUID().uuidString)")!
        // Keep the unit and cycle migrations out of the request log.
        defaults.set(true, forKey: SettingsStore.unitPreferenceMigratedKey)
        defaults.set(true, forKey: SettingsStore.cycleOptInMigratedKey)
        return defaults
    }

    nonisolated static func consumeStream(_ stream: InputStream) -> Data? {
        stream.open()
        defer { stream.close() }
        var buf = Data()
        var raw = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&raw, maxLength: 4096)
            guard read > 0 else { break }
            buf.append(raw, count: read)
        }
        return buf.isEmpty ? nil : buf
    }

    /// The server's side: the stored account language and what was written.
    private final class RouterState: @unchecked Sendable {
        var storedLocale: String?
        var writes: [String] = []
        var failStatus: Int?
        init(storedLocale: String?, failStatus: Int? = nil) {
            self.storedLocale = storedLocale
            self.failStatus = failStatus
        }
    }

    private func installRouter(_ state: RouterState) {
        let hkJSON = #"{"data":{"entries":[],"lastSyncedAt":null},"error":null}"#
        MockURLProtocol.install { req in
            let path = req.url?.path ?? ""
            func answer(_ status: Int, _ body: String) -> (HTTPURLResponse, Data?) {
                (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            switch path {
            case "/api/user/profile":
                let locale = state.storedLocale.map { "\"\($0)\"" } ?? "null"
                return answer(200, """
                {"data":{"username":"anna","displayName":"Anna","email":"anna@example.com",\
                "avatarUrl":null,"dateOfBirth":null,"gender":null,"heightCm":175,\
                "locale":\(locale),"timezone":"Europe/Berlin","moodReminderEnabled":false},"error":null}
                """)
            case "/api/integrations/healthkit":
                return answer(200, hkJSON)
            case "/api/auth/me":
                return answer(200, #"{"data":{"id":"u1","username":"anna","avatarUrl":null},"error":null}"#)
            case "/api/auth/me/locale":
                guard req.httpMethod == "PUT" else { return answer(405, #"{"data":null,"error":"method"}"#) }
                let body = req.httpBody ?? req.httpBodyStream.flatMap(Self.consumeStream(_:))
                let sent = body
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                    .flatMap { $0["locale"] as? String } ?? ""
                state.writes.append(sent)
                if let status = state.failStatus {
                    return answer(status, #"{"data":null,"error":"nope"}"#)
                }
                state.storedLocale = sent
                return answer(200, #"{"data":{"locale":"\#(sent)"},"error":null}"#)
            default:
                return answer(404, #"{"data":null,"error":"not found"}"#)
            }
        }
    }

    // MARK: - empty → set

    @Test("An account without a language gets the device language, once, also after a restart")
    func emptyAccountLanguageIsFilledOnce() async {
        let defaults = makeDefaults()
        let state = RouterState(storedLocale: nil)
        installRouter(state)

        await AppLanguage.$pinnedPreferredLanguage.withValue("de-DE") {
            let store = makeStore(defaults: defaults)
            await store.load()
            #expect(state.writes == ["de"])
            #expect(store.profile?.locale == "de")
            #expect(defaults.bool(forKey: SettingsStore.accountLanguageBackfillSettledKey))

            // Restart: a fresh store over the same defaults reads the stored
            // language and writes nothing.
            let restarted = makeStore(defaults: defaults)
            await restarted.load()
            #expect(state.writes == ["de"])
            #expect(restarted.profile?.locale == "de")
        }
    }

    @Test("Every shipped language is sent by its plain code", arguments: [
        ("de-AT", "de"), ("en-US", "en"), ("nl_BE", "nl"), ("ko-KR", "ko"), ("es-MX", "es"),
    ])
    func shippedLanguagesAreSentByCode(tag: String, code: String) async {
        let state = RouterState(storedLocale: nil)
        installRouter(state)
        await AppLanguage.$pinnedPreferredLanguage.withValue(tag) {
            await makeStore(defaults: makeDefaults()).load()
        }
        #expect(state.writes == [code])
    }

    // MARK: - set → unchanged

    @Test("A stored account language is never replaced by the device language")
    func storedAccountLanguageIsKept() async {
        let defaults = makeDefaults()
        let state = RouterState(storedLocale: "en")
        installRouter(state)

        await AppLanguage.$pinnedPreferredLanguage.withValue("de-DE") {
            let store = makeStore(defaults: defaults)
            await store.load()
            await store.load()
            #expect(state.writes.isEmpty)
            #expect(store.profile?.locale == "en")
            #expect(state.storedLocale == "en")
        }
    }

    @Test("A stored language the app does not ship is kept as well")
    func storedForeignLanguageIsKept() async {
        let state = RouterState(storedLocale: "fr")
        installRouter(state)
        await AppLanguage.$pinnedPreferredLanguage.withValue("de-DE") {
            await makeStore(defaults: makeDefaults()).load()
        }
        #expect(state.writes.isEmpty)
        #expect(state.storedLocale == "fr")
    }

    // MARK: - unknown device language → nothing

    @Test("A device language the app does not ship sends nothing", arguments: ["fr-FR", "pt-BR", "ja", ""])
    func unknownDeviceLanguageSendsNothing(tag: String) async {
        let defaults = makeDefaults()
        let state = RouterState(storedLocale: nil)
        installRouter(state)

        await AppLanguage.$pinnedPreferredLanguage.withValue(tag) {
            let store = makeStore(defaults: defaults)
            await store.load()
            #expect(state.writes.isEmpty)
            #expect(store.profile?.locale == nil)
            // Nothing settled: a later language change on the device may still fill it.
            #expect(!defaults.bool(forKey: SettingsStore.accountLanguageBackfillSettledKey))
        }
    }

    // MARK: - failures

    @Test("A refused language settles the attempt: no second write on the next load")
    func refusalIsNotRepeated() async {
        let defaults = makeDefaults()
        let state = RouterState(storedLocale: nil, failStatus: 422)
        installRouter(state)

        await AppLanguage.$pinnedPreferredLanguage.withValue("nl-NL") {
            let store = makeStore(defaults: defaults)
            await store.load()
            await store.load()
            #expect(state.writes == ["nl"])
            #expect(store.profile?.locale == nil)
            #expect(store.error == nil)
        }
    }

    @Test("A server error leaves the attempt open: the next load tries again")
    func transientFailureIsRetried() async {
        let defaults = makeDefaults()
        let state = RouterState(storedLocale: nil, failStatus: 503)
        installRouter(state)

        await AppLanguage.$pinnedPreferredLanguage.withValue("de-DE") {
            let store = makeStore(defaults: defaults)
            await store.load()
            #expect(!defaults.bool(forKey: SettingsStore.accountLanguageBackfillSettledKey))
            #expect(store.error == nil)

            state.failStatus = nil
            await store.load()
            #expect(state.writes.last == "de")
            #expect(state.storedLocale == "de")
            #expect(store.profile?.locale == "de")
        }
    }

    @Test("Logout clears the settled flag, so the next account is looked at afresh")
    func logoutClearsTheFlag() async {
        let defaults = makeDefaults()
        let state = RouterState(storedLocale: nil)
        installRouter(state)

        await AppLanguage.$pinnedPreferredLanguage.withValue("de-DE") {
            let store = makeStore(defaults: defaults)
            await store.load()
            #expect(defaults.bool(forKey: SettingsStore.accountLanguageBackfillSettledKey))
            store.clearOnLogout()
            #expect(!defaults.bool(forKey: SettingsStore.accountLanguageBackfillSettledKey))
        }
    }

    // MARK: - the mapping

    @Test("chosen(preferredLanguage:) has no English fallback")
    func chosenHasNoFallback() {
        #expect(AppLanguage.chosen(preferredLanguage: "de-DE") == .de)
        #expect(AppLanguage.chosen(preferredLanguage: "EN_gb") == .en)
        #expect(AppLanguage.chosen(preferredLanguage: "fr-FR") == nil)
        #expect(AppLanguage.chosen(preferredLanguage: "") == nil)
        #expect(AppLanguage.chosen(preferredLanguage: nil) == nil)
        // The fallback mapping stays what it was.
        #expect(AppLanguage.resolve("fr-FR") == .en)
    }
}

// swiftlint:enable force_unwrapping
