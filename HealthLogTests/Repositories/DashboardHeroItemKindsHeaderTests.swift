import Foundation
import Testing
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif

// swiftlint:disable force_unwrapping

/// Server 1.50.0 (#203, server PR #1697, feature key
/// `dashboard.hero-item-kinds-declared`): a Bearer `PUT /api/dashboard/widgets`
/// keeps the stored state of every ask-only category (`feature_offer`) the
/// request does not name in `X-HealthLog-Hero-Item-Kinds`. With the key the app
/// names every kind it knows; without it the request carries no header, as
/// before. Asserted on the request the transport really sent.
@Suite("X-HealthLog-Hero-Item-Kinds auf PUT /api/dashboard/widgets", .serialized, .mockURLSession)
struct DashboardHeroItemKindsHeaderTests {
    private func makeAPI() -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            cfAccessClientID: nil,
            cfAccessClientToken: nil,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.0",
            buildNumber: "1"
        )
        return APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
    }

    private func layout() -> DashboardWidgetLayout {
        DashboardWidgetLayout(widgets: [
            DashboardWidgetConfig(id: DashboardWidgetId.weight, visible: true, tileVisible: true, order: 0)
        ]).settingEnabledHeroItemKinds([.doseWindow, .featureOffer])
    }

    /// Saves `layout()` through the real repository and returns the header of
    /// every request sent (`nil` where it was missing).
    private func sentHeaders(declared: Bool, featureKeys: String? = nil) async throws -> [String?] {
        let repo = DashboardRepository(api: makeAPI(), heroItemKindsDeclared: { declared }, featureKeys: { featureKeys })
        let headers = HeaderRecorder()
        MockURLProtocol.install { req in
            headers.record(req.value(forHTTPHeaderField: HeroItemKind.declaredHeader), method: req.httpMethod)
            let http = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (http, Data(#"{"version":1,"widgets":[],"updatedAt":"T1"}"#.utf8))
        }
        _ = try await repo.setWidgetLayout(layout())
        return headers.values
    }

    @Test("Mit dem Key nennt der Layout-PUT alle Arten, die die App kennt")
    func headerWithKey() async throws {
        let values = try await sentHeaders(declared: true)
        #expect(values.count == 1)
        let sent: String? = values.first.flatMap { $0 }
        let value = try #require(sent)
        #expect(value == HeroItemKind.declaredHeaderValue(featureKeys: nil))
        #expect(value.split(separator: ",").map(String.init) == HeroItemKind.allCases.filter { $0 != .sleepRating }.map(\.rawValue))
        #expect(value.contains("feature_offer"))
        #expect(!value.contains("sleep_rating"))
    }

    @Test("Server 1.51 mit sleep.night-rating: der Layout-PUT nennt auch sleep_rating")
    func headerNamesSleepRatingWithKey() async throws {
        let keys = "dashboard.hero-item-kinds-declared\nsleep.night-rating"
        let values = try await sentHeaders(declared: true, featureKeys: keys)
        let value = try #require(values.first.flatMap { $0 })
        #expect(value.split(separator: ",").map(String.init) == HeroItemKind.allCases.map(\.rawValue))
        #expect(value.hasSuffix("feature_offer,sleep_rating"))
    }

    @Test("Ohne den Key (Server 1.49) sendet der Layout-PUT keinen Header")
    func noHeaderWithoutKey() async throws {
        let values = try await sentHeaders(declared: false)
        #expect(values.count == 1)
        #expect(values.first == .some(nil))
    }

    @Test("Der Header-Wert spiegelt HERO_ITEM_KINDS des Servers; der Server hält danach nichts mehr fest")
    func headerValueMatchesServerList() {
        // Verbatim `HERO_ITEM_KINDS` (`src/lib/daily/priority-item.ts`, release/v1.50.0):
        // `PRIORITY_ITEM_KINDS` followed by `ASK_ONLY_CATEGORIES`.
        let serverKinds = [
            "coach_checkin", "dose_window", "preventive_care", "sync_issue", "milestone",
            "ecg_new_recording", "tension_window", "same_time_baseline", "upcoming_visit", "feature_offer"
        ]
        #expect(HeroItemKind.declaredHeader.lowercased() == "x-healthlog-hero-item-kinds")
        #expect(HeroItemKind.declaredHeaderValue(featureKeys: nil) == serverKinds.joined(separator: ","))
        // Server 1.51 appends `sleep_rating` to `ASK_ONLY_CATEGORIES`.
        #expect(
            HeroItemKind.declaredHeaderValue(featureKeys: "sleep.night-rating")
                == (serverKinds + ["sleep_rating"]).joined(separator: ",")
        )
        // `heldHeroItemKinds` (`held-kinds.ts`): split on ",", trim, and hold
        // every ask-only category the set does not name.
        let askOnly = ["feature_offer", "sleep_rating"]
        let named = Set(HeroItemKind.declaredHeaderValue(featureKeys: "sleep.night-rating").split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
        })
        #expect(askOnly.filter { !named.contains($0) }.isEmpty)
    }

    @Test("Der Key kommt aus den gemerkten /api/version-Features")
    func keyIsRemembered() throws {
        #expect(ServerFeatureKey.dashboardHeroItemKindsDeclared.rawValue == "dashboard.hero-item-kinds-declared")
        let name = "hero-kinds-declared-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(!ServerFeatureKeys.isOpen(.dashboardHeroItemKindsDeclared, defaults: defaults))
        ServerFeatureKeys.record(["daily.asks"], defaults: defaults)
        #expect(!ServerFeatureKeys.isOpen(.dashboardHeroItemKindsDeclared, defaults: defaults))
        ServerFeatureKeys.record(["dashboard.hero-item-kinds-declared"], defaults: defaults)
        #expect(ServerFeatureKeys.isOpen(.dashboardHeroItemKindsDeclared, defaults: defaults))
    }
}

/// The hero-kinds header of every PUT the transport sent.
private final class HeaderRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String?] = []

    func record(_ value: String?, method: String?) {
        guard method == "PUT" else { return }
        lock.lock()
        defer { lock.unlock() }
        stored.append(value)
    }

    var values: [String?] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}
