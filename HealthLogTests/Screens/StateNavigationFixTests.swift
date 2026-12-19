import Foundation
@testable import HealthLog
import Testing

/// Bughunt 5, states and navigation (Z4, Z5, Z7).
@MainActor
@Suite("State and navigation fixes")
struct StateNavigationFixTests {
    @Test("Z4: a pushed seizure page loads, fails or says missing, never stays blank")
    func seizureDetailPhases() {
        typealias Screen = SeizureEventDetailScreen
        #expect(Screen.phase(hasEvent: false, diaryLoaded: false, isLoading: false, hasError: false, notFound: false) == .loading)
        #expect(Screen.phase(hasEvent: false, diaryLoaded: false, isLoading: true, hasError: false, notFound: false) == .loading)
        #expect(Screen.phase(hasEvent: false, diaryLoaded: false, isLoading: false, hasError: true, notFound: false) == .failed)
        #expect(Screen.phase(hasEvent: false, diaryLoaded: true, isLoading: false, hasError: false, notFound: true) == .missing)
        // Not in the window is not "not found" yet: the store still looks beyond it.
        #expect(Screen.phase(hasEvent: false, diaryLoaded: true, isLoading: false, hasError: false, notFound: false) == .loading)
        #expect(Screen.phase(hasEvent: true, diaryLoaded: true, isLoading: true, hasError: true, notFound: true) == .shown)
    }

    @Test("Z5: switching inactive allergies off filters the loaded list, the records stay")
    func allergiesFilterLocally() {
        func allergy(_ id: String, _ status: AllergyStatus) -> AllergyDTO {
            AllergyDTO(
                id: id, substance: id, category: .medication, type: .allergy,
                severity: nil, status: status, onsetAt: nil,
                reaction: nil, note: nil, createdAt: "", updatedAt: ""
            )
        }
        let records = [allergy("a", .inactive), allergy("b", .resolved)]
        #expect(AllergiesListScreen.visibleRecords(records, includeInactive: true).count == 2)
        #expect(AllergiesListScreen.visibleRecords(records, includeInactive: false).isEmpty)
        let mixed = records + [allergy("c", .active)]
        #expect(AllergiesListScreen.visibleRecords(mixed, includeInactive: false).map(\.id) == ["c"])
    }

    @Test("Z7: an offline toggle the outbox keeps reports no failure, a refused one does and can be cleared")
    func injectionSiteQueuedWriteIsNoError() async {
        let api = ScriptedDocumentsAPI()
        api.route = { _, _, _ in throw HLError.offline }
        let store = InjectionSitePrefsStore(repo: InjectionSitePrefsRepository(api: api))
        let site = InjectionSite.serverCases[0]
        await store.toggle(site)
        #expect(store.error == nil)
        #expect(store.isExcluded(site))

        api.route = { _, _, _ in throw HLError.server(status: 422, code: nil, message: "invalid") }
        await store.toggle(site)
        #expect(store.error != nil)
        #expect(store.isExcluded(site))
        store.clearError()
        #expect(store.error == nil)
    }

    @Test("N2: the lab threshold nudge opens the lab values, not Today")
    func labsLinkOpensLabs() throws {
        let url = try #require(URL(string: "healthlog://labs"))
        #expect(DeepLinkRoute(url: url) == .labs)
        let router = AppRouter()
        router.applyShellLayout(ShellLayout(sizeClass: .compact, enabledSections: Set(SidebarDestination.allCases)))
        router.apply(.labs, isAuthenticated: true)
        #expect(router.selectedTab == .more)
        #expect(router.morePath.count == 1)
    }
}
