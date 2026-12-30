#if canImport(ActivityKit)
    import ActivityKit
    import Foundation
    @testable import HealthLog
    import Testing

    /// #321: the reconcile around the plan ahead. It starts the due dose's
    /// Activity first, which can take a while; a sign-out in that time must not
    /// leave the last account's next dose with iOS.
    @Suite("The reconcile numbers its plan ahead before it waits")
    @MainActor
    struct MedicationAheadReconcileTests {
        /// Due now, and again in six hours.
        private static func medication(now: Date) -> Medication {
            let parts = [now, now.addingTimeInterval(6 * 3600)].map {
                Calendar.current.dateComponents([.hour, .minute], from: $0)
            }
            return Medication(
                id: "account-a", name: "Lisinopril", dose: "5 mg",
                schedule: MedicationSchedule(times: parts.map { TimeOfDay(hour: $0.hour ?? 0, minute: $0.minute ?? 0) }.sorted()),
                notificationsEnabled: true, active: true
            )
        }

        private func wait(until done: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
            for _ in 0 ..< 2000 where !done() {
                try? await Task.sleep(for: .milliseconds(1))
            }
            #expect(done(), sourceLocation: sourceLocation)
        }

        @Test("signed out while the due dose's Activity is still starting")
        func signedOutWhileStarting() async {
            let controller = SlowController(), now = Date.now
            AppContainer.reconcileMedicationLiveActivity(
                controller: controller, medications: [Self.medication(now: now)], intakes: [], now: now
            )
            await wait { controller.isStarting }
            AppContainer.reconcileMedicationLiveActivity(controller: controller, medications: [], intakes: [], now: now)
            await wait { controller.passes == 1 }
            controller.finishStart()
            await wait { controller.passes == 2 }
            #expect(controller.host.log.isEmpty, "the last account's dose is not planned")
        }

        @Test("without a sign-out the same reading plans the dose in six hours")
        func undisturbed() async {
            let controller = SlowController(), now = Date.now
            controller.finishStart()
            await AppContainer.reconcileMedicationLiveActivityAwaiting(
                controller: controller, medications: [Self.medication(now: now)], intakes: [], now: now
            )
            #expect(controller.host.log == ["request account-a"])
        }

        @Test("the silent sound is in the app: without it iOS rings beside the reminder")
        func silentSoundIsBundled() {
            let name = MedicationLiveActivityController.silentSound as NSString
            #expect(Bundle.main.url(forResource: name.deletingPathExtension, withExtension: name.pathExtension) != nil)
        }
    }

    /// Starts an Activity as slowly as the test wants; plans like the real one.
    @MainActor
    private final class SlowController: MedicationLiveActivityReconciling {
        let areActivitiesEnabled = true
        let host = AheadHostDouble()
        private let planner = MedicationAheadPlanner()
        private(set) var isStarting = false
        private(set) var passes = 0
        private var mayFinish = false

        func finishStart() {
            mayFinish = true
        }

        @discardableResult
        func start(
            medicationId: String, medicationName _: String, doseText _: String,
            scheduledFireDate _: Date, isOverdue _: Bool, now _: Date
        ) async -> String? {
            isStarting = true
            while !mayFinish {
                await Task.yield()
            }
            return medicationId
        }

        func end(
            medicationId _: String, finalStatus _: MedicationActivityAttributes.ContentState.Status,
            countdownTarget _: Date, dismissalPolicy _: ActivityUIDismissalPolicy
        ) async {}

        func endAll(dismissalPolicy _: ActivityUIDismissalPolicy) async {}

        func endAll(except _: String, dismissalPolicy _: ActivityUIDismissalPolicy) async {}

        func beginAheadPass() -> UInt64 {
            planner.begin()
        }

        func planAhead(_ ahead: MedicationLiveActivityPlan.Ahead) async {
            await planner.plan(ahead, on: host)
            passes += 1
        }
    }
#endif
