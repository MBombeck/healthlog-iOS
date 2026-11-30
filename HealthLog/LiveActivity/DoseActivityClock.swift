import Foundation

/// **The one clock of both dose Live Activities** (the app's own and the one
/// the push relay starts).
///
/// A Live Activity is rendered when it is updated and once more when its
/// stale date passes, never in between. Whatever a view reads from the time
/// of a render is therefore frozen until the next one: build 330 put the
/// stale date on the due time to get a render there, which spent the one
/// render the "Check status" net needs at `missedAfter`, and the relay's
/// caption said "remaining" beside a clock that already counted up.
///
/// So the clock carries no render time at all. It is the due time, shown as
/// `Text(target, style: .timer)`, which counts down to it and on from it by
/// itself, and a caption that is true on both sides of it. Only what a
/// content state itself says (the server's `due` and `overdue`, the app's
/// `isOverdue`) changes the caption, and a state arrives with its own render.
public struct DoseActivityClock: Equatable, Sendable {
    public enum Caption: Equatable, Sendable {
        /// True before and after the due time: the clock counts the distance
        /// to it either way.
        case aroundDue
        /// The server said the dose is due.
        case due
        /// The server, or the app by the server's window, said it is overdue.
        case overdue
        /// The countdown runs to the end of a snooze.
        case snoozed
    }

    /// The instant the timer counts down to and then up from.
    public let target: Date
    public let caption: Caption

    public init(target: Date, caption: Caption) {
        self.target = target
        self.caption = caption
    }
}

public extension DoseActivityClock {
    /// **How the clock is drawn**, on a lit screen and on the dimmed one
    /// (Always-On, `isLuminanceReduced`).
    ///
    /// Device finding on build 333: dimmed, the system spells a
    /// `Text(_, style: .timer)` out ("1 hour and 35 minutes"), which broke the
    /// card. A `Text(timerInterval:)` keeps its digits there and only blanks
    /// the seconds ("1:35:--", as wide as the digits). It stands at 0:00
    /// outside its range, so it cannot be the lit clock; dimmed it is the one
    /// text that keeps the format.
    enum Face: Equatable, Sendable {
        /// Lit: one timer text, down to the due time and on from it.
        case running
        /// Dimmed, rendered before the due time: counts down to it.
        case countdown(ClosedRange<Date>)
        /// Dimmed, rendered after the due time: counts on from it.
        case countUp(ClosedRange<Date>)
    }

    /// The face for one render. Only the dimmed faces read the time of the
    /// render: a dimmed countdown that passes the due time stands at 0:00
    /// until the next render or until the screen lights up.
    func face(dimmed: Bool, renderedAt now: Date) -> Face {
        guard dimmed else { return .running }
        return now < target ? .countdown(now ... target) : .countUp(target ... .distantFuture)
    }
}

public extension HealthLogDoseContentState {
    /// The caption of an open dose, from the state alone.
    var clockCaption: DoseActivityClock.Caption? {
        guard isOpen else { return nil }
        switch status {
        case .overdue: return .overdue
        case .due: return .due
        case .snoozed: return .snoozed
        case .pending: return isOverdue ? .overdue : .aroundDue
        case .taken, .skipped, .unknown: return nil
        }
    }

    /// The clock of the relay's Activity: while the dose is open and the
    /// state names an instant.
    var clock: DoseActivityClock? {
        guard let caption = clockCaption, let target = countdownDate else { return nil }
        return DoseActivityClock(target: target, caption: caption)
    }

    /// The clock a surface shows: none on a stale Activity, which asks to
    /// check the status and counts nothing.
    func clock(isStale: Bool) -> DoseActivityClock? {
        isStale ? nil : clock
    }
}

#if canImport(ActivityKit)
    extension MedicationActivityAttributes.ContentState {
        /// The clock of the app's own Activity: only while the dose is open
        /// and not snoozed (#188 (6): nothing counts during a snooze).
        var clock: DoseActivityClock? {
            guard status == .pending, !confirmed else { return nil }
            return DoseActivityClock(target: countdownTarget, caption: isOverdue ? .overdue : .aroundDue)
        }

        /// The stale date a local write of this state carries: the instant up
        /// to which an open state vouches for itself, none otherwise. At that
        /// instant the system renders once more and the Activity says "Check
        /// status" (``surface(now:isStale:resolvedTaken:)``).
        var localStaleDate: Date? {
            status == .pending && !confirmed ? verifiedUntil : nil
        }
    }
#endif
