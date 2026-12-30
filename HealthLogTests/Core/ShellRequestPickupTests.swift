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

    // MARK: - While the app lock is undecided

    @Test("A held request stays parked and comes out once when the hold ends", arguments: ParkedRequest.allCases)
    func heldRequest(request: ParkedRequest) {
        let router = AppRouter()
        router.holdsRequests = true
        request.make(on: router)
        #expect(!request.take(from: router), "came out while the lock was undecided")
        #expect(!request.take(from: router), "came out while the lock was undecided")
        router.holdsRequests = false
        #expect(request.take(from: router), "lost")
        #expect(!request.take(from: router), "came out twice")
    }

    @Test("A mood tap from the background waits for Face ID, and for no longer than the foreground without a lock", arguments: [
        (away: TimeInterval(31), locks: true), (away: TimeInterval(5), locks: false)
    ])
    func tapFromBackground(away: TimeInterval, locks: Bool) {
        let router = AppRouter()
        var clock = AppLockClock()
        var locked = false
        let left = Date(timeIntervalSince1970: 1_790_000_000)
        func phase(_ phase: ScenePhase, _ now: Date) -> Bool {
            let due = clock.scenePhaseChanged(to: phase, now: now, eligible: true, lockEnabled: true, lockBusy: locked)
            locked = locked || due
            router.holdsRequests = clock.holdsRequests(locked: locked)
            return due
        }
        #expect(!phase(.background, left))
        // iOS hands the tap over while the scene is on its way back.
        #expect(!phase(.inactive, left.addingTimeInterval(away)))
        router.requestMoodQuickEntry()
        let edge = router.shellRequestEdge
        #expect(router.consumeShellRequests().isEmpty, "the old shell must not take it")

        #expect(phase(.active, left.addingTimeInterval(away)) == locks)
        if locks {
            #expect(router.consumeShellRequests().isEmpty)
            locked = false
            clock.didUnlock()
            router.holdsRequests = clock.holdsRequests(locked: locked)
        }
        #expect(router.shellRequestEdge != edge, "a view on screen sees the hold end")
        #expect(router.consumeShellRequests() == [.mood])
    }

    @Test("Without the lock, or behind a system dialog, nothing is held")
    func noHold() {
        var off = AppLockClock()
        _ = off.scenePhaseChanged(to: .background, now: .now, eligible: true, lockEnabled: false, lockBusy: false)
        #expect(!off.holdsRequests(locked: false))
        var dialog = AppLockClock()
        _ = dialog.scenePhaseChanged(to: .inactive, now: .now, eligible: true, lockEnabled: true, lockBusy: false)
        #expect(!dialog.holdsRequests(locked: false))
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

/// Every one-shot request the router parks: how it is made, and whether it
/// comes out.
enum ParkedRequest: CaseIterable, Sendable {
    case mood, intake, measure, captureTab, coach, symptom, insightsPage, score, reminderLanding, inviteNotice

    @MainActor
    func make(on router: AppRouter) {
        switch self {
        case .mood: router.requestMoodQuickEntry()
        case .intake: router.requestMedicationQuickIntake()
        case .measure: router.requestMeasure(prefill: .weight)
        case .captureTab:
            router.applyShellLayout(ShellLayout(sizeClass: .compact, enabledSections: Set(SidebarDestination.allCases)))
            router.requestCapture()
        case .coach: router.apply(.coach, isAuthenticated: true)
        case .symptom: router.requestSymptomQuickEntry()
        case .insightsPage: router.apply(.insights(metric: "weight"), isAuthenticated: true)
        case .score: router.requestScore(.sleepScore)
        case .reminderLanding: router.apply(.medicationDue(id: "m1", slot: nil), isAuthenticated: true)
        case .inviteNotice: router.apply(.invite(token: "t"), isAuthenticated: true)
        }
    }

    @MainActor
    func take(from router: AppRouter) -> Bool {
        switch self {
        case .mood: router.consumeShellRequests() == [.mood]
        case .intake: router.consumeShellRequests() == [.medicationQuickIntake]
        case .measure: router.consumeShellRequests() == [.measurePrefill(.weight)]
        case .captureTab: router.consumeStrandedCaptureTab()
        case .coach: router.consumeAskCoachRequest()
        case .symptom: router.consumeSymptomQuickEntryRequest()
        case .insightsPage: router.consumePendingInsightsMetric() == .some("weight")
        case .score: router.consumePendingScore() == .sleepScore
        case .reminderLanding: router.consumeMedicationLanding()?.medicationId == "m1"
        case .inviteNotice: router.consumeInviteNotice()
        }
    }
}
