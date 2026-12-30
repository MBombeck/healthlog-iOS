import Foundation
#if canImport(UserNotifications)
    import UserNotifications
#endif

/// **Befund 7 (BUGHUNT-2-AUTH): say it when the session ended.**
///
/// A session the server ended (from 1.50 at the latest 180 days after
/// sign-in, `401 auth.refresh.invalid`) is usually noticed by a background
/// request: a HealthKit delivery, a background sync, a silent push. The 401
/// cascade then removes every scheduled reminder, as it must on a shared
/// device, and from that moment a person who relies on the app for medication
/// reminders gets none, without being told. This is the one local
/// notification that tells them, posted after the cascade cleared the old
/// ones. It names no medication, no value, no account: only that the session
/// ended and reminders wait for the next sign-in.
enum SessionEndedNotice {
    /// One identifier: a second end before the person opens the app replaces
    /// the first notice instead of stacking.
    static let requestIdentifier = "hl.session.ended"
    static let categoryIdentifier = "hl.session.ended"

    static var title: String {
        String(localized: "session.ended.notification.title")
    }

    static var body: String {
        String(localized: "session.ended.notification.body")
    }

    #if canImport(UserNotifications)
        /// Delivered at once (`trigger: nil`), with the default sound.
        static func request() -> UNNotificationRequest {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.categoryIdentifier = categoryIdentifier
            content.sound = .default
            NotificationGrouping.apply(to: content)
            return UNNotificationRequest(identifier: requestIdentifier, content: content, trigger: nil)
        }

        /// Posts the notice. Without notification permission the system drops
        /// it, which is the right answer: nothing was promised then either.
        @MainActor
        static func post(center: UNUserNotificationCenter = .current()) async {
            do {
                try await center.add(request())
            } catch {
                HLLog.notifications.warning("Session-ended notice not scheduled.")
            }
        }
    #endif
}
