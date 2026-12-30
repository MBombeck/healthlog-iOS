@testable import HealthLog
import SwiftUI
import Testing

/// Cmd-, opens Settings on the More stack, the way the gear of the More
/// page does, in every layout: More is the tab of the compact bar and the
/// foot of the regular sidebar.
@MainActor
@Suite("Shell Settings command")
struct ShellSettingsCommandTests {
    private static let allOpen = Set(SidebarDestination.allCases)

    @Test(
        "Settings land on More with one page pushed, from any place",
        arguments: [UserInterfaceSizeClass.compact, .regular]
    )
    func settingsLandOnMore(sizeClass: UserInterfaceSizeClass) {
        let router = AppRouter()
        router.applyShellLayout(ShellLayout(sizeClass: sizeClass, enabledSections: Self.allOpen))
        router.selectedTab = .insights
        router.morePath.append(MoreRoute.labs)
        router.morePath.append(MoreRoute.measurements)

        router.requestSettings()

        #expect(router.selectedTab == .more)
        #expect(router.morePath.count == 1)
    }

    @Test("A second Cmd-, keeps Settings as the only page")
    func repeatedRequestDoesNotStack() {
        let router = AppRouter()
        router.requestSettings()
        router.requestSettings()
        #expect(router.morePath.count == 1)
    }
}
