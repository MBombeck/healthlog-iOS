import Foundation
#if canImport(UserNotifications)
    import UserNotifications

    /// **What a "Taken" or "Skip" outside the app came to, said where the app
    /// is not on screen.**
    ///
    /// The banner's buttons and the critical alarm's close what they sit on
    /// the moment they are pressed. A dose the server refused for good, or one
    /// that could not even be kept on the phone, left no trace but a log line:
    /// the person had answered, and the dose was open. The widget, the control
    /// and Siri say it on their own surface; these two say it with a notice.
    @MainActor
    enum MedicationActionNotice {
        enum Outcome: Equatable, Sendable {
            /// Saved.
            case recorded
            /// Kept on the phone, on its way. Nothing to say.
            case queued
            /// Taken before, elsewhere: no second dose was recorded.
            case alreadyTaken(MedicationAlreadyTaken)
            /// Nothing was saved and nothing will be.
            case notSaved
        }

        /// The one reading of a dose write's error, the same as the widget's.
        nonisolated static func outcome(of error: Error?) -> Outcome {
            if let already = error as? MedicationAlreadyTaken { return .alreadyTaken(already) }
            return switch WidgetDoseOutcomeStore.kind(signedIn: true, error: error) {
            case .recorded: .recorded
            case .queued: .queued
            case .notSaved: .notSaved
            }
        }

        /// The notice for `outcome`, `nil` where there is nothing to say.
        nonisolated static func request(
            for outcome: Outcome,
            medicationId: String?,
            scheduledFor: Date? = nil,
            waited: Bool = false
        ) -> UNNotificationRequest? {
            let content = UNMutableNotificationContent()
            switch outcome {
            case .recorded, .queued:
                return nil
            case let .alreadyTaken(already):
                content.title = String(localized: "med.already_taken.title")
                content.body = already.message
                content.interruptionLevel = .passive
                NotificationGrouping.apply(
                    to: content, eventType: MedicationIntakeRecordedPush.eventType, medicationId: medicationId
                )
                // Hide content in notifications: no time, no source in the store.
                NotificationContentPrivacy.apply(to: content, kind: .healthData)
                return UNNotificationRequest(identifier: "med-already-taken-\(UUID().uuidString)", content: content, trigger: nil)
            case .notSaved:
                // Names no medication and no dose, so there is nothing to hide
                // and the notice says the same with every setting.
                content.title = String(localized: "med.action_not_saved.title")
                // `waited`: it sat in the queue, and Home can send it again.
                content.body = waited
                    ? String(localized: "med.dose_not_saved.body") : String(localized: "med.action_not_saved.body")
                content.sound = .default
                // The tap opens the dose; recording it takes the notice away.
                content.userInfo["medicationId"] = medicationId
                content.userInfo["scheduledFor"] = scheduledFor.map(NotificationService.iso8601String(from:))
                NotificationGrouping.apply(to: content)
                return UNNotificationRequest(identifier: "med-not-saved-\(UUID().uuidString)", content: content, trigger: nil)
            }
        }

        /// How a notice reaches the system (a test seam).
        static var post: @MainActor (UNNotificationRequest) async throws -> Void = {
            try await UNUserNotificationCenter.current().add($0)
        }

        static func tell(_ outcome: Outcome, medicationId: String?, scheduledFor: Date? = nil, waited: Bool = false) async {
            guard let request = request(
                for: outcome, medicationId: medicationId, scheduledFor: scheduledFor, waited: waited
            ) else { return }
            // A Focus may hold back a confirmation, never that a dose is lost.
            if outcome != .notSaved, FocusFilterSuppression.shouldSuppress(request: request) { return }
            do {
                try await post(request)
            } catch {
                HLLog.notifications.error(
                    "med action notice failed err=\(LogSanitizer.redact(String(describing: error)), privacy: .public)"
                )
            }
        }
    }
#endif
