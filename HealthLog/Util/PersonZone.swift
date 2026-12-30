import Foundation

/// **The person's zone: one for everything a date or time is picked and shown
/// in** (web, iPhone and Android alike, HealthLog #2279).
///
/// It is the zone of the profile. Plan, reminders and day boundaries live
/// there, so a dose shown or picked in the phone's zone stood hours beside its
/// slot for anyone travelling. Where the phone runs on another clock, the zone
/// is named beside the time (``HLZoneNote``).
///
/// `.current` is left for what is about the device itself: Apple Health's own
/// days, and whether the account should follow the phone.
public extension TimeZone {
    static var person: TimeZone {
        #if os(watchOS)
            // As the phone sent it, else the wrist's own clock.
            PersonZone.pinned ?? WatchPersonZone.shared.current ?? .current
        #else
            PersonZone.pinned ?? ProfileDay.timeZone
        #endif
    }
}

public extension Calendar {
    /// The device's calendar (its first weekday, its locale) in the person's
    /// zone.
    static var person: Calendar {
        var calendar = Calendar.current
        calendar.timeZone = .person
        return calendar
    }
}

/// Lets a test read the app as somebody whose profile is in another zone than
/// the machine it runs on.
enum PersonZone {
    @TaskLocal static var pinned: TimeZone?
}
