// swiftlint:disable force_unwrapping
import Foundation
@testable import HealthLog
import Testing
import UserNotifications

// #193 (server 1.50.0, HealthLog#1587): the "ready for Wallet" push
// `EMERGENCY_CARD_WALLET_READY`, behind `profile.emergency-card-wallet-ready-push`.
// A tap reads `/api/auth/me` again and goes straight to the add sheet (or to
// Wallet when the pass is there); anything else opens the card without an
// error and without a swipe-away. The swipe-away posts the dismissal.

private func readyApple(
    state: EmergencyWalletApple.State? = .available,
    pass: EmergencyWalletPass? = walletPass()
) -> EmergencyWalletApple {
    EmergencyWalletApple(
        available: true,
        reason: .ok,
        passTypeIdentifier: "pass.dev.healthlog.emergency",
        pass: pass,
        state: state
    )
}

@MainActor
@Suite("Emergency wallet ready push: the store (#193)")
struct EmergencyWalletReadyPushStoreTests {
    let library = FakeWalletLibrary()
    let ledger: EmergencyWalletLedger

    init() throws {
        let defaults = try #require(UserDefaults(suiteName: "wallet-ready-\(UUID().uuidString)"))
        ledger = EmergencyWalletLedger(defaults: defaults)
    }

    func store(_ transport: FakeWalletTransport, featureOpen: Bool = true, record: EmergencyWalletRecord = .owner) -> EmergencyWalletStore {
        EmergencyWalletStore(
            transport: transport,
            library: library,
            ledger: ledger,
            featureOpen: { featureOpen },
            stateOpen: { true },
            record: { record },
            origin: { walletOrigin },
            sleep: { _ in }
        )
    }

    @Test("a live pass of an available card: read again, downloaded, the add sheet is prepared")
    func availableOpensAddSheet() async {
        let transport = FakeWalletTransport(status: .success(readyApple()), downloads: [.success(.pass(Data([7]), state: .live))])
        let wallet = store(transport)
        #expect(await wallet.readyPushTapped() == .addSheet)
        #expect(transport.statusCalls == 1)
        #expect(transport.records == [.owner])
        #expect(library.prepared == [Data([7])])
        #expect(wallet.preparedAdd != nil)
        #expect(transport.readyDismissCalls == 0, "a tap is never a no")
    }

    @Test("the pass is already in Wallet: open it there, no download")
    func installedOpensWallet() async {
        library.installedSerials = ["ser-1"]
        let transport = FakeWalletTransport(status: .success(readyApple()))
        let wallet = store(transport)
        #expect(await wallet.readyPushTapped() == .viewInWallet(URL(string: "shoebox://card/ser-1")))
        #expect(transport.downloadCalls == 0)
        #expect(wallet.preparedAdd == nil)
    }

    @Test("not available, withdrawn, 404, 503 or offline: the card as it stands, no notice")
    func unavailableOpensCard() async {
        let cases: [(EmergencyWalletApple?, [Result<EmergencyWalletPassDownload, Error>])] = [
            (readyApple(state: .relayNotReady), []),
            (readyApple(state: .notConfigured), []),
            (readyApple(pass: walletPass(state: .voided)), []),
            (readyApple(pass: nil), []),
            (nil, []),
            (readyApple(), [.success(.gone)]),
            (readyApple(), [.success(.signerUnavailable(retryAfter: 60))]),
            (readyApple(), [.failure(HLError.offline)])
        ]
        for (apple, downloads) in cases {
            let transport = FakeWalletTransport(status: .success(apple), downloads: downloads)
            let wallet = store(transport)
            #expect(await wallet.readyPushTapped() == .openCard)
            #expect(wallet.notice == nil)
            #expect(wallet.preparedAdd == nil)
            #expect(transport.readyDismissCalls == 0)
        }
        let failing = FakeWalletTransport(status: .failure(HLError.offline))
        #expect(await store(failing).readyPushTapped() == .openCard)
    }

    @Test("without the key, or on a ward's record, the tap reads nothing")
    func gated() async {
        let transport = FakeWalletTransport(status: .success(readyApple()))
        #expect(await store(transport, featureOpen: false).readyPushTapped() == .openCard)
        #expect(await store(transport, record: .guardian).readyPushTapped() == .openCard)
        #expect(transport.statusCalls == 0)
        await store(transport, featureOpen: false).readyPushDismissed()
        #expect(transport.readyDismissCalls == 0)
    }

    @Test("the swipe-away posts the dismissal once")
    func dismissPosts() async {
        let transport = FakeWalletTransport(status: .success(readyApple()))
        await store(transport).readyPushDismissed()
        #expect(transport.readyDismissCalls == 1)
        #expect(transport.statusCalls == 0)
    }
}

@Suite("Emergency wallet ready push: relay template and category (#193)")
struct EmergencyWalletReadyPushTemplateTests {
    private func plaintext(type: String, category: String?) throws -> RelayPlaintext {
        var ui: [String: Any] = [:]
        if let category {
            ui["category"] = category
            ui["thread"] = category
        }
        let object: [String: Any] = [
            "v": 1, "id": "01JTESTWALLETREADY000000000", "t": type, "ui": ui,
            "n": ["title": "Your emergency card is ready", "body": "Add it to Apple Wallet on this iPhone."]
        ]
        let json = try #require(RelayJSON(any: object))
        return RelayPlaintext(version: 1, type: type, id: "01JTESTWALLETREADY000000000", issuedAt: 1, expiresAt: 2, json: json)
    }

    @Test("the sealed alert shows the server's text, carries the category and is known by its template")
    func sealed() throws {
        let opened = try plaintext(type: "EMERGENCY_CARD_WALLET_READY", category: "EMERGENCY_CARD_WALLET_READY")
        #expect(RelayTemplate.isKnownAlert("EMERGENCY_CARD_WALLET_READY"))
        let content = RelayNotificationRebuilder.content(
            for: opened, placeholderTitle: "HealthLog", placeholderBody: "New notification", secretCategory: { _ in nil }
        )
        #expect(content.title == "Your emergency card is ready")
        #expect(content.body == "Add it to Apple Wallet on this iPhone.")
        #expect(content.categoryIdentifier == "EMERGENCY_CARD_WALLET_READY")
        #expect(content.threadIdentifier == "EMERGENCY_CARD_WALLET_READY")
        #expect(content.userInfo["eventType"] as? String == "EMERGENCY_CARD_WALLET_READY")
    }

    @Test("the discreet form keeps the server's text and is known by its category")
    func discreet() throws {
        let opened = try plaintext(type: "REMINDER", category: "EMERGENCY_CARD_WALLET_READY")
        let content = RelayNotificationRebuilder.content(
            for: opened, placeholderTitle: "HealthLog", placeholderBody: "New notification", secretCategory: { _ in nil }
        )
        #expect(content.categoryIdentifier == "EMERGENCY_CARD_WALLET_READY")
        #expect(content.userInfo["eventType"] as? String == "EMERGENCY_CARD_WALLET_READY")
        // Another discreet reminder stays what it was.
        let other = try plaintext(type: "REMINDER", category: "MOOD_REMINDER")
        #expect(!RelayTemplate.isEmergencyWalletReady(other))
    }

    @Test("the category asks for the swipe-away and offers no actions")
    func category() {
        let category = NotificationService.emergencyWalletReadyCategory
        #expect(category.identifier == "EMERGENCY_CARD_WALLET_READY")
        #expect(category.options.contains(.customDismissAction))
        #expect(category.actions.isEmpty)
        #expect(ServerFeatureKey(rawValue: "profile.emergency-card-wallet-ready-push") == .emergencyCardWalletReadyPush)
    }
}

@MainActor
@Suite("Emergency wallet ready push: tap and swipe-away (#193)", .serialized, .mockURLSession)
struct EmergencyWalletReadyPushRoutingTests {
    static let env = AppEnvironment(
        baseURL: URL(string: "https://test.healthlog.local")!,
        bundleID: "dev.healthlog.app",
        appVersion: "1.7.0",
        buildNumber: "1"
    )

    final class Calls {
        var taps = 0
        var dismisses = 0
        var opened: [URL] = []
    }

    func service(
        feature: Bool,
        outcome: EmergencyWalletStore.ReadyPushOutcome,
        router: AppRouter,
        calls: Calls
    ) -> NotificationService {
        let keychain = InMemoryKeychain()
        let svc = NotificationService(
            api: APIClient(environment: Self.env, keychain: keychain, sessionConfiguration: .mock()),
            environment: Self.env,
            keychain: keychain,
            deepLinks: DeepLinkRouter(router: router, isAuthenticated: { true })
        )
        svc.emergencyWalletReadyFeature = { feature }
        svc.emergencyWalletReadyTap = {
            calls.taps += 1
            return outcome
        }
        svc.emergencyWalletReadyDismiss = { calls.dismisses += 1 }
        svc.openExternalURL = { calls.opened.append($0) }
        return svc
    }

    private func payload(eventType: String? = "EMERGENCY_CARD_WALLET_READY") -> APNsPayload? {
        var info: [AnyHashable: Any] = ["aps": ["alert": ["title": "t", "body": "b"]]]
        if let eventType { info["eventType"] = eventType }
        return APNsPayload.parse(userInfo: info)
    }

    @Test("a tap that prepared the add sheet, or found nothing to add, opens About me")
    func tapOpensAboutMe() async {
        for outcome in [EmergencyWalletStore.ReadyPushOutcome.addSheet, .openCard] {
            let router = AppRouter()
            let calls = Calls()
            let svc = service(feature: true, outcome: outcome, router: router, calls: calls)
            await svc.dispatchAction(actionID: UNNotificationDefaultActionIdentifier, payload: payload())
            #expect(calls.taps == 1)
            #expect(calls.dismisses == 0, "a tap is never a swipe-away")
            #expect(router.selectedTab == .more)
            #expect(router.morePath.count == 1)
        }
    }

    @Test("the pass in Wallet opens there; the category alone is enough to know the push")
    func tapOpensWallet() async {
        let router = AppRouter()
        let calls = Calls()
        let url = URL(string: "shoebox://card/ser-1")
        let svc = service(feature: true, outcome: .viewInWallet(url), router: router, calls: calls)
        await svc.dispatchAction(
            actionID: UNNotificationDefaultActionIdentifier,
            payload: payload(eventType: nil),
            category: "EMERGENCY_CARD_WALLET_READY"
        )
        #expect(calls.opened == [url].compactMap { $0 })
        #expect(router.selectedTab == .home)
    }

    @Test("the swipe-away reports the dismissal and opens nothing")
    func dismissReports() async {
        let router = AppRouter()
        let calls = Calls()
        let svc = service(feature: true, outcome: .openCard, router: router, calls: calls)
        await svc.dispatchAction(actionID: UNNotificationDismissActionIdentifier, payload: payload())
        #expect(calls.dismisses == 1)
        #expect(calls.taps == 0)
        #expect(router.selectedTab == .home)
    }

    @Test("update path: without the key the push is routed as before, nothing is reported")
    func withoutKey() async {
        let router = AppRouter()
        let calls = Calls()
        let svc = service(feature: false, outcome: .addSheet, router: router, calls: calls)
        await svc.dispatchAction(actionID: UNNotificationDismissActionIdentifier, payload: payload())
        await svc.dispatchAction(actionID: UNNotificationDefaultActionIdentifier, payload: payload())
        #expect(calls.taps == 0)
        #expect(calls.dismisses == 0)
        #expect(router.morePath.isEmpty)
    }

    @Test("the live dismissal is a bodiless POST to the ready-push route")
    func dismissRequest() async throws {
        nonisolated(unsafe) var method: String?
        nonisolated(unsafe) var path: String?
        nonisolated(unsafe) var bodyLength = -1
        MockURLProtocol.install { req in
            method = req.httpMethod
            path = req.url?.path
            bodyLength = req.httpBody?.count ?? 0
            let response = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(#"{"data":{"dismissed":true},"error":null}"#.utf8))
        }
        let keychain = InMemoryKeychain()
        try keychain.setString("token", forKey: KeychainKey.authToken)
        let api = APIClient(environment: Self.env, keychain: keychain, sessionConfiguration: .mock())
        try await EmergencyWalletRepository(api: api).dismissReadyPush()
        #expect(method == "POST")
        #expect(path == "/api/emergency-card/wallet/apple/ready-push/dismiss")
        #expect(bodyLength == 0)
    }
}
