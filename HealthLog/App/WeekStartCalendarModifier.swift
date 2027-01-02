import SwiftUI

/// Date pickers and every view that reads `\.calendar` start their weeks on
/// the account's pinned first day of the week (server 1.51.0, #216).
///
/// Under `AUTO`, and on a server that sends no `weekStart` (1.50 and older),
/// the inherited calendar passes through untouched: the device's own first
/// weekday, as before.
struct WeekStartCalendarModifier: ViewModifier {
    @Environment(\.calendar) private var inherited

    func body(content: Content) -> some View {
        content.environment(
            \.calendar,
            Self.calendar(inherited, stored: HLWeekStart.stored(in: HLWeekStart.observed.value))
        )
    }

    static func calendar(_ base: Calendar, stored: HLWeekStart?) -> Calendar {
        guard let first = stored?.calendarWeekday else { return base }
        var calendar = base
        calendar.firstWeekday = first
        return calendar
    }
}
