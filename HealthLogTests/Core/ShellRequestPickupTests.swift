@testable import HealthLog
import SwiftUI
import Testing

/// Z1 — with the app lock on, the foreground that bumps a request counter
/// also takes the shell off screen. The shell built after Face ID must still
/// get the request, once.
@MainActor
@Suite("Shell request pickup")
struct ShellRequestPickupTests {
    private static let allOpen = Set(SidebarDestination.allCases)

    @Test("A mood request made before the shell mounts comes out once")
    func moodRequestBeforeMount() {
        let router = AppRouter()
        router.requestMoodQuickEntry()
        #expect(router.consumeShellRequests() == [.mood])
        #expect(router.consumeShellRequests().isEmpty)
    }

    @Test("Intake, prefill and regular capture requests survive an unmounted shell")
    func otherRequestsBeforeMount() {
        let router = AppRouter()
        router.applyShellLayout(ShellLayout(sizeClass: .regular, enabledSections: Self.allOpen))
        router.requestMedicationQuickIntake()
        router.requestMeasure(prefill: .weight)
        router.requestCapture()
        #expect(router.consumeShellRequests() == [.medicationQuickIntake, .measurePrefill(.weight), .capture])
        #expect(router.consumeShellRequests().isEmpty)
    }

    @Test("A compact capture before the mount opens the picker once and leaves Log")
    func compactCaptureBeforeMount() {
        let router = AppRouter()
        router.applyShellLayout(ShellLayout(sizeClass: .compact, enabledSections: Self.allOpen))
        router.requestCapture()
        #expect(router.consumeStrandedCaptureTab())
        #expect(router.selectedTab != .measure)
        #expect(!router.consumeStrandedCaptureTab())
    }

    @Test("Coach and symptom requests come out once each")
    func screenRequests() {
        let router = AppRouter()
        router.requestSymptomQuickEntry()
        router.apply(.coach, isAuthenticated: true)
        #expect(router.consumeSymptomQuickEntryRequest())
        #expect(!router.consumeSymptomQuickEntryRequest())
        #expect(router.consumeAskCoachRequest())
        #expect(!router.consumeAskCoachRequest())
    }

    @Test("A request taken on its edge does not come again on the next appearance")
    func edgeThenAppear() {
        let router = AppRouter()
        router.requestMoodQuickEntry()
        _ = router.consumeShellRequests()
        router.requestMoodQuickEntry()
        #expect(router.consumeShellRequests() == [.mood])
        #expect(router.consumeShellRequests().isEmpty)
    }
}
