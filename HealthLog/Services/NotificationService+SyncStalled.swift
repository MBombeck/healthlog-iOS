import Foundation
#if canImport(UserNotifications)
    import UserNotifications
#endif

#if canImport(UserNotifications) && canImport(UIKit)

    /// Server 1.50.0 (#198): a source that delivers every day went quiet
    /// (``SyncStalledPush``). An ordinary alert with no actions; the tap is
    /// routed in `NotificationService+PushURL.swift`, and for Apple Health the
    /// foreground pass that every `.active` transition starts does the upload.
    extension NotificationService {
        nonisolated static let categorySyncStalled = SyncStalledPush.eventType

        /// Registered without actions, so the banner offers none (the server
        /// asks for no buttons on `SYNC_STALLED`).
        nonisolated static var syncStalledCategory: UNNotificationCategory {
            UNNotificationCategory(
                identifier: categorySyncStalled,
                actions: [],
                intentIdentifiers: [],
                options: []
            )
        }
    }

#endif
