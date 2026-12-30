#if canImport(UserNotifications) && canImport(UIKit)
    import Foundation
    @testable import HealthLog
    import Testing
    import UserNotifications

    /// #324: thread and relevance of every notification builder.
    @Suite("Notification grouping: thread and relevance (#324)")
    @MainActor
    struct NotificationGroupingTests {
        private static let now = Date(timeIntervalSince1970: 1_800_000_000)

        private static func expect(
            _ content: UNNotificationContent,
            _ thread: String,
            _ relevance: Double,
            sourceLocation: SourceLocation = #_sourceLocation
        ) {
            #expect(content.threadIdentifier == thread, sourceLocation: sourceLocation)
            #expect(content.relevanceScore == relevance, sourceLocation: sourceLocation)
        }

        private static func medication(_ id: String) -> Medication {
            Medication(
                id: id, name: "Lisinopril", dose: "5 mg",
                schedule: MedicationSchedule(times: [TimeOfDay(hour: 8, minute: 0)]),
                notificationsEnabled: true, active: true
            )
        }

        // MARK: - Builders

        @Test("Every dose reminder is filed under its medication, at the top")
        func doses() throws {
            let intake = MedicationIntake(
                id: "i-1", medicationId: "med-a", scheduledAt: Self.now.addingTimeInterval(3600), status: .pending
            )
            let backup = try #require(NotificationService.buildLocalBackupRequest(for: intake, now: Self.now))
            Self.expect(backup.content, "medication-med-a", 1)

            let reopened = MedicationReminderReopen.content(
                for: Self.medication("med-b"), slot: .init(medicationId: "med-b", scheduledAt: Self.now)
            )
            Self.expect(reopened, "medication-med-b", 1)

            let payload = APNsPayload(
                title: "Lisinopril", body: "5 mg", eventType: nil, metricType: nil, deepLink: nil,
                isContentAvailable: false, medicationId: "med-c", scheduleId: nil, scheduledFor: Self.now
            )
            Self.expect(NotificationService.buildMedicationSnoozeRequest(payload: payload).content, "medication-med-c", 1)

            let local = NotificationService.buildLocalReminderRequest(
                id: "r", title: "t", body: "b", at: Self.now.addingTimeInterval(600),
                category: NotificationService.categoryMedication,
                userInfo: NotificationService.medicationUserInfo(medicationId: "med-d", scheduleId: nil, scheduledFor: Self.now),
                now: Self.now
            )
            Self.expect(local.content, "medication-med-d", 1)
        }

        #if canImport(SpeziScheduler)
            @Test("The scheduler's banner is filed under its medication")
            func schedulerDose() {
                let content = UNMutableNotificationContent()
                HealthLogStandard.rewriteMedicationNotificationContent(
                    taskID: MedicationsSchedulerModule.taskID(medicationID: "med-42", scheduleSlot: 0), content: content
                )
                Self.expect(content, "medication-med-42", 1)
            }
        #endif

        @Test("Mood, its snooze, measurement reminders, supply and hints each have their own pile")
        func otherKinds() {
            Self.expect(NotificationService.buildMoodReminderRequest(hour: 20).content, "MOOD_REMINDER", 0.4)
            Self.expect(NotificationService.buildMoodSnoozeRequest(payload: nil).content, "MOOD_REMINDER", 0.4)
            Self.expect(NotificationService.buildLowSupplyRequest(
                medicationID: "med-a", medicationName: "Lisinopril", runwayDays: 4
            ).content, "MEDICATION_LOW_STOCK", 0.3)
            Self.expect(NotificationService.buildLocalReminderRequest(
                id: "m", title: "t", body: "b", at: Self.now.addingTimeInterval(600),
                category: NotificationService.categoryMeasurementReminder, now: Self.now
            ).content, "MEASUREMENT_REMINDER", 0.6)
            Self.expect(NotificationService.buildThresholdNudgeRequest(
                ThresholdNudgeContent(title: "t", body: "b", deepLink: nil), breachKey: "k"
            ).content, "THRESHOLD_NUDGE", 0.1)
        }

        @Test("The signed-out notice does not sink below a nudge")
        func sessionEnded() {
            Self.expect(SessionEndedNotice.request().content, SessionEndedNotice.categoryIdentifier, 0.6)
        }

        // MARK: - The rule

        @Test("The server's dose reminder moves from the shared pile to its medication")
        func serverDose() {
            let placed = NotificationGrouping.placement(
                eventType: "MEDICATION_REMINDER", category: "secret", medicationId: "med-a", thread: "MEDICATION_REMINDER"
            )
            #expect(placed == .init(thread: "medication-med-a", relevance: 1))
        }

        @Test("A confirmation joins its medication, below the reminders")
        func confirmation() {
            #expect(NotificationGrouping.placement(
                eventType: "MEDICATION_INTAKE_RECORDED", category: nil, medicationId: "med-a"
            ) == .init(thread: "medication-med-a", relevance: 0.1))
            #expect(NotificationGrouping.placement(
                eventType: "MEDICATION_INTAKE_RECORDED", category: nil, medicationId: nil
            ).thread == "MEDICATION_INTAKE_RECORDED")
        }

        @Test("Other events keep the server's thread; an unnamed alert keeps the middle score")
        func serverEvents() {
            #expect(NotificationGrouping.placement(
                eventType: "MEDICATION_LOW_STOCK", category: nil, medicationId: "med-a", thread: "MEDICATION_LOW_STOCK"
            ) == .init(thread: "MEDICATION_LOW_STOCK", relevance: 0.3))
            #expect(NotificationGrouping.placement(
                eventType: "SAFETY_FLOOR_ALERT", category: nil, medicationId: "med-a", thread: "SAFETY_FLOOR_ALERT"
            ) == .init(thread: "SAFETY_FLOOR_ALERT", relevance: 0.6))
            #expect(NotificationGrouping.placement(eventType: nil, category: nil, medicationId: nil).thread.isEmpty)
        }
    }
#endif
