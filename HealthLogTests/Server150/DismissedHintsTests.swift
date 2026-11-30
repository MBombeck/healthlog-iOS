import Foundation
@testable import HealthLog
import Testing

// Server 1.50, feature `account.dismissed-hints` (#203): `/api/auth/me`
// carries `dismissedHints`, the ids of the one-time hints the account has
// closed, and `PATCH /api/auth/me/dismissed-hints` changes the list. A hint
// the app shares with the web is closed when its id or its family is listed.
// Without the key nothing is closed and nothing is asked.

@Suite("Server 1.50: closed hints on the account")
@MainActor
struct DismissedHintsTests {
    // MARK: - Rules

    @Test("the families are the server's registry, word for word")
    func families() {
        #expect(Set(DismissedHint.Family.allCases.map(\.rawValue)) == [
            "timeline-readiness", "ai-setup", "ai-consent-request", "correlation-seasonal", "i18n-banner", "getting-started",
            "labs-changes"
        ])
    }

    @Test("an id is a family or family.member; a member the server would refuse is never built")
    func ids() throws {
        #expect(DismissedHint(.aiConsentRequest).id == "ai-consent-request")
        #expect(try #require(DismissedHint(.i18nBanner, member: "fr")).id == "i18n-banner.fr")
        #expect(try #require(DismissedHint(.gettingStarted, member: "extra:visit")).id == "getting-started.extra:visit")
        #expect(DismissedHint(.i18nBanner, member: "") == nil)
        #expect(DismissedHint(.i18nBanner, member: "fr.ca") == nil)
        #expect(DismissedHint(.i18nBanner, member: "fränkisch") == nil)
        #expect(DismissedHint(.gettingStarted, member: String(repeating: "a", count: 65)) == nil)
    }

    @Test("closed when the id or its family is listed; a neighbour family does not count")
    func closedRule() throws {
        let french = try #require(DismissedHint(.i18nBanner, member: "fr"))
        #expect(DismissedHints.isDismissed(french, in: ["i18n-banner.fr"]))
        #expect(DismissedHints.isDismissed(french, in: ["i18n-banner"]))
        #expect(!DismissedHints.isDismissed(french, in: ["i18n-banner.de", "ai-setup"]))
        #expect(!DismissedHints.isDismissed(DismissedHint(.gettingStarted), in: ["getting-started-x", "getting-started.profile"]))
        #expect(!DismissedHints.isDismissed(DismissedHint(.aiConsentRequest), in: [String]()))
    }

    @Test("the next list: restore takes a family's members along, dismiss adds once, newest last, capped")
    func nextList() {
        let current = ["getting-started", "getting-started.profile", "getting-started-x", "ai-setup"]
        #expect(DismissedHints.next(current, restore: ["getting-started"]) == ["getting-started-x", "ai-setup"])
        #expect(DismissedHints.next(["ai-setup"], dismiss: ["ai-setup", "i18n-banner.fr"]) == ["ai-setup", "i18n-banner.fr"])
        let many = (0 ..< 205).map { "getting-started.r\($0)" }
        let capped = DismissedHints.next(many)
        #expect(capped.count == DismissedHints.maximum && capped.last == "getting-started.r204")
    }

    // MARK: - Wire

    @Test("auth/me with the list, without it (a 1.49 server) and with a mistyped one")
    func decodesAuthMe() throws {
        let decoder = JSONDecoder.hlDefault
        let with = try decoder.decode(
            AuthMeDismissedHints.self,
            from: Data(#"{"id":"u","dismissedHints":["ai-setup","i18n-banner.fr"]}"#.utf8)
        )
        #expect(with.dismissedHints == ["ai-setup", "i18n-banner.fr"])
        #expect(try decoder.decode(AuthMeDismissedHints.self, from: Data(#"{"id":"u"}"#.utf8)).dismissedHints == nil)
        #expect(try decoder.decode(AuthMeDismissedHints.self, from: Data(#"{"dismissedHints":"all"}"#.utf8)).dismissedHints == nil)
    }

    @Test("the PATCH body leaves an empty list out")
    func patchBody() throws {
        let only = try JSONSerialization.jsonObject(with: JSONEncoder.hlDefault.encode(DismissedHintsPatch(
            dismiss: ["ai-setup"],
            restore: []
        ))) as? [String: [String]]
        #expect(only == ["dismiss": ["ai-setup"]])
        let both = try JSONSerialization.jsonObject(with: JSONEncoder.hlDefault.encode(DismissedHintsPatch(
            dismiss: ["a"],
            restore: ["b"]
        ))) as? [String: [String]]
        #expect(both == ["dismiss": ["a"], "restore": ["b"]])
    }

    // MARK: - Store

    private static let consent = DismissedHint(.aiConsentRequest)

    private func makeStore(
        _ transport: ScriptedHintsTransport,
        open: Bool = true,
        user: String? = "u1",
        defaults: UserDefaults
    ) -> DismissedHintsStore {
        DismissedHintsStore(transport: transport, userID: { user }, isOpen: { open }, defaults: defaults)
    }

    private static func scratchDefaults() throws -> (UserDefaults, String) {
        let suite = "s150.hints.\(UUID().uuidString)"
        return try (#require(UserDefaults(suiteName: suite)), suite)
    }

    @Test("without the key the store is inert: nothing closed, nothing asked, no close offered")
    func withoutKey() async throws {
        let (defaults, suite) = try Self.scratchDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = ScriptedHintsTransport(server: ["ai-consent-request"])
        let store = makeStore(transport, open: false, defaults: defaults)
        #expect(!store.isAvailable)
        await store.refresh()
        await store.dismiss(Self.consent)
        #expect(!store.isDismissed(Self.consent))
        #expect(await transport.calls.isEmpty)
    }

    @Test("a hint closed on the web is closed here after the read")
    func closedElsewhere() async throws {
        let (defaults, suite) = try Self.scratchDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = ScriptedHintsTransport(server: ["ai-consent-request", "i18n-banner"])
        let store = makeStore(transport, defaults: defaults)
        #expect(!store.isDismissed(Self.consent))
        await store.refresh()
        #expect(store.isDismissed(Self.consent))
        #expect(try store.isDismissed(#require(DismissedHint(.i18nBanner, member: "ko"))))
        #expect(!store.isDismissed(DismissedHint(.aiSetup)))
    }

    @Test("closing counts at once and is written once; the answer is the stored list")
    func dismissOnline() async throws {
        let (defaults, suite) = try Self.scratchDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = ScriptedHintsTransport(server: ["ai-setup"])
        let store = makeStore(transport, defaults: defaults)
        await store.dismiss(Self.consent)
        #expect(store.isDismissed(Self.consent))
        #expect(await transport.calls == [.change(dismiss: ["ai-consent-request"], restore: [])])
        #expect(store.snapshot.server == ["ai-setup", "ai-consent-request"])
        #expect(store.snapshot.dismiss.isEmpty)
        // Closing it again writes nothing.
        await store.dismiss(Self.consent)
        #expect(await transport.calls.count == 1)
    }

    @Test("offline: closed here at once, kept across a relaunch, written with the next read")
    func dismissOffline() async throws {
        let (defaults, suite) = try Self.scratchDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = ScriptedHintsTransport(server: [])
        await transport.fail(with: .offline)
        let store = makeStore(transport, defaults: defaults)
        await store.dismiss(Self.consent)
        #expect(store.isDismissed(Self.consent))
        #expect(store.snapshot.dismiss == ["ai-consent-request"])

        // A new process: the same account still sees it closed.
        let relaunched = makeStore(transport, defaults: defaults)
        #expect(relaunched.isDismissed(Self.consent))
        // Still offline: the read fails too, the close keeps waiting.
        await relaunched.refresh()
        #expect(relaunched.snapshot.dismiss == ["ai-consent-request"])

        await transport.fail(with: nil)
        await relaunched.refresh()
        #expect(relaunched.snapshot.dismiss.isEmpty)
        #expect(relaunched.snapshot.server == ["ai-consent-request"])
        #expect(relaunched.isDismissed(Self.consent))
    }

    @Test("a refused write (422) is never sent again: no loop, the hint stays closed on this device")
    func refused() async throws {
        let (defaults, suite) = try Self.scratchDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = ScriptedHintsTransport(server: [])
        await transport.fail(with: .server(status: 422, code: "validation_error", message: "unknown hint id"), readsFail: false)
        let store = makeStore(transport, defaults: defaults)
        await store.dismiss(Self.consent)
        #expect(store.isDismissed(Self.consent))
        #expect(store.snapshot.dismiss.isEmpty)
        #expect(store.snapshot.localOnly == ["ai-consent-request"])
        await store.refresh()
        await store.refresh()
        let writes = await transport.calls.filter { $0 != .list }
        #expect(writes.count == 1)
        #expect(store.isDismissed(Self.consent))
    }

    @Test("a server error or a rate limit is repeated, a 4xx the server would refuse again is not")
    func refusalRule() {
        #expect(DismissedHintsStore.isRefusedForGood(.server(status: 422, code: nil, message: "")))
        #expect(DismissedHintsStore.isRefusedForGood(.server(status: 413, code: nil, message: "")))
        #expect(!DismissedHintsStore.isRefusedForGood(.server(status: 500, code: nil, message: "")))
        #expect(!DismissedHintsStore.isRefusedForGood(.offline))
        #expect(!DismissedHintsStore.isRefusedForGood(.rateLimited(retryAfter: 5)))
        #expect(!DismissedHintsStore.isRefusedForGood(.unauthorized))
    }

    @Test("restore brings the hint back at once and on the server")
    func restores() async throws {
        let (defaults, suite) = try Self.scratchDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = ScriptedHintsTransport(server: ["ai-consent-request"])
        let store = makeStore(transport, defaults: defaults)
        await store.refresh()
        #expect(store.isDismissed(Self.consent))
        await store.restore(Self.consent)
        #expect(!store.isDismissed(Self.consent))
        #expect(await transport.calls.last == .change(dismiss: [], restore: ["ai-consent-request"]))
        #expect(store.snapshot.server.isEmpty)
        // A close that never reached the server is taken back without a write.
        await transport.fail(with: .offline)
        await store.dismiss(Self.consent)
        let before = await transport.calls.count
        await store.restore(Self.consent)
        #expect(!store.isDismissed(Self.consent))
        #expect(store.snapshot.dismiss.isEmpty && store.snapshot.restore.isEmpty)
        #expect(await transport.calls.count == before)
    }

    @Test("the list is the account's: another account starts empty, the first one finds its own again")
    func perAccount() async throws {
        let (defaults, suite) = try Self.scratchDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = ScriptedHintsTransport(server: [])
        let first = makeStore(transport, user: "u1", defaults: defaults)
        await first.dismiss(Self.consent)
        let second = makeStore(ScriptedHintsTransport(server: []), user: "u2", defaults: defaults)
        #expect(!second.isDismissed(Self.consent))
        first.clearOnLogout()
        #expect(first.snapshot == DismissedHintsStore.Snapshot())
        #expect(makeStore(transport, user: "u1", defaults: defaults).isDismissed(Self.consent))
        #expect(!makeStore(transport, user: nil, defaults: defaults).isDismissed(Self.consent))
    }

    @Test("update path: an installation that never stored a list reads as nothing closed")
    func updatePath() throws {
        let (defaults, suite) = try Self.scratchDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        // The 1.6 flag of the coach card stays where it is and is not migrated.
        defaults.set(true, forKey: "dev.healthlog.app.coach.hero.dismissed")
        let store = makeStore(ScriptedHintsTransport(server: []), defaults: defaults)
        #expect(!store.isDismissed(Self.consent))
        #expect(store.effectiveList.isEmpty)
        #expect(defaults.bool(forKey: "dev.healthlog.app.coach.hero.dismissed"))
    }
}

/// A server that keeps a list, counts its calls and can be switched off.
private actor ScriptedHintsTransport: DismissedHintsTransport {
    enum Call: Equatable {
        case list
        case change(dismiss: [String], restore: [String])
    }

    private var server: [String]
    private var failure: HLError?
    private var readsFail = true
    private(set) var calls: [Call] = []

    init(server: [String]) {
        self.server = server
    }

    func fail(with error: HLError?, readsFail: Bool = true) {
        failure = error
        self.readsFail = readsFail
    }

    func list() async throws -> [String]? {
        calls.append(.list)
        if let failure, readsFail { throw failure }
        return server
    }

    func change(dismiss: [String], restore: [String]) async throws -> [String] {
        calls.append(.change(dismiss: dismiss, restore: restore))
        if let failure { throw failure }
        server = DismissedHints.next(server, dismiss: dismiss, restore: restore)
        return server
    }
}
