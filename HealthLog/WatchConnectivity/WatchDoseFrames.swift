import Foundation

// MARK: - The dose widget over time (#366)

/// What the dose complication shows from ``date`` on.
public struct WatchDoseFrame: Sendable, Equatable {
    public let date: Date
    public let glance: WatchSnapshot.DoseGlance
    /// The day's count, `nil` when the snapshot's is of an earlier day.
    public let counts: Counts?
    /// A tap waits for the phone's answer.
    public let isSending: Bool
    /// One has waited too long for it.
    public let isUnsure: Bool

    public struct Counts: Sendable, Equatable {
        public let taken: Int
        public let scheduled: Int
    }

    /// The dose named, `nil` when none is.
    public var dose: WatchSnapshot.Dose? {
        if case let .dose(dose) = glance { return dose }
        return nil
    }

    /// Whether `other` draws the same picture. When a dose turns overdue its
    /// phase changes, not what the face says.
    func looksLike(_ other: WatchDoseFrame) -> Bool {
        guard counts == other.counts, isSending == other.isSending, isUnsure == other.isUnsure else { return false }
        guard let mine = dose, let theirs = other.dose else { return glance == other.glance }
        return mine.medicationName == theirs.medicationName && mine.scheduledAt == theirs.scheduledAt
            && mine.doseText == theirs.doseText && mine.isInjection == theirs.isInjection
    }
}

public extension WatchSnapshot {
    /// How far ahead the dose timeline is drawn.
    static let doseTimelineSpan: TimeInterval = 36 * 60 * 60

    /// Every moment after `now` at which a dose surface can say something
    /// else: a dose's own times, midnight, and the ends of trust in this
    /// snapshot. Each has its frame, so nothing has to be read again on a
    /// clock.
    func doseMoments(after now: Date, calendar: Calendar = .current) -> [Date] {
        let ageLimit = generatedAt.addingTimeInterval(Self.nextDoseMaxAge + 1)
        let moments = nextDoseBoundaries(after: now) + todayBoundaries(after: now, calendar: calendar) + [ageLimit]
        let end = now.addingTimeInterval(Self.doseTimelineSpan)
        return Array(Set(moments.filter { $0 > now && $0 <= end })).sorted()
    }

    func doseFrame(at date: Date, calendar: Calendar = .current, tracker: WatchDoseTracker) -> WatchDoseFrame {
        let day = doses(on: date, calendar: calendar) ?? []
        return WatchDoseFrame(
            date: date,
            glance: doseGlance(now: date, calendar: calendar, tracker: tracker),
            counts: isStaleForToday(now: date, calendar: calendar)
                ? nil : WatchDoseFrame.Counts(taken: takenCount, scheduled: scheduledCount),
            isSending: tracker.isSending(day, now: date),
            isUnsure: tracker.isUnsure(day, now: date)
        )
    }

    /// The dose complication's timeline. `offsets` adds moments around each
    /// dose time (the Smart Stack window).
    func doseFrames(
        from now: Date, calendar: Calendar = .current, tracker: WatchDoseTracker, offsets: [TimeInterval] = []
    ) -> [WatchDoseFrame] {
        let end = now.addingTimeInterval(Self.doseTimelineSpan)
        let extra = (doses + (extras?.upcomingDoses ?? [])).filter(\.isActionable)
            .flatMap { dose in offsets.map { dose.scheduledAt.addingTimeInterval($0) } }
            .filter { $0 > now && $0 <= end }
        let dates = Set(doseMoments(after: now, calendar: calendar) + tracker.moments(after: now) + extra).sorted()
        return ([now] + dates).map { doseFrame(at: $0, calendar: calendar, tracker: tracker) }
    }
}

// MARK: - Which widgets a change concerns

/// The watch widgets by their WidgetKit kind. The names stay, so widgets
/// already on a face survive an update.
public enum WatchWidgetKind {
    public static let nextDose = "dev.healthlog.app.watch.nextDose"
    public static let healthScore = "dev.healthlog.app.watch.healthScore"
    public static let latestMeasurement = "dev.healthlog.app.watch.latestMeasurement"
}

/// **#366 — reload only what changed.** The system grants a day's reloads
/// sparingly, and every push used to spend one for all three widgets.
public enum WatchWidgetReload {
    /// The phone widget's rule (`WidgetTimelinePolicy.needsFreshStamp`): an
    /// unchanged state still moves its age forward after this long.
    public static let stampRefreshInterval: TimeInterval = 60 * 60

    public static func kinds(from old: WatchSnapshot?, to new: WatchSnapshot, calendar: Calendar = .current) -> Set<String> {
        guard let old, !new.isCleared, !new.endsAccount(of: old) else {
            return [WatchWidgetKind.nextDose, WatchWidgetKind.healthScore, WatchWidgetKind.latestMeasurement]
        }
        var kinds: Set<String> = []
        if old.latestMeasurement != new.latestMeasurement { kinds.insert(WatchWidgetKind.latestMeasurement) }
        let oldScore = old.healthScore
        let newScore = new.healthScore
        let sameDay = switch (oldScore?.asOf, newScore?.asOf) {
        case (nil, nil): true
        case let (before?, after?): calendar.isDate(before, inSameDayAs: after)
        default: false
        }
        if oldScore?.score != newScore?.score || oldScore?.band != newScore?.band || !sameDay {
            kinds.insert(WatchWidgetKind.healthScore)
        }
        return kinds
    }

    /// Whether the dose widget has to be drawn again. `drawnStamp` is the
    /// `generatedAt` its timeline was last built from.
    public static func dosesChanged(
        from old: (snapshot: WatchSnapshot, tracker: WatchDoseTracker)?,
        to new: (snapshot: WatchSnapshot, tracker: WatchDoseTracker),
        drawnStamp: Date?,
        now: Date,
        calendar: Calendar = .current
    ) -> Bool {
        guard let old, let drawnStamp else { return true }
        let stamp = new.snapshot.generatedAt
        if !calendar.isDate(drawnStamp, inSameDayAs: stamp) || abs(stamp.timeIntervalSince(drawnStamp)) >= stampRefreshInterval {
            return true
        }
        // The age alone is judged above; here both are as fresh as each other.
        var before = old.snapshot
        before.generatedAt = stamp
        let dates = [now] + before.doseMoments(after: now, calendar: calendar) + new.snapshot.doseMoments(after: now, calendar: calendar)
            + old.tracker.moments(after: now) + new.tracker.moments(after: now)
        return dates.contains { date in
            !before.doseFrame(at: date, calendar: calendar, tracker: old.tracker)
                .looksLike(new.snapshot.doseFrame(at: date, calendar: calendar, tracker: new.tracker))
        }
    }
}

// MARK: - Which snapshot stands

/// How a snapshot reached the watch.
public enum WatchSnapshotChannel: Sendable {
    /// Delivered now, the phone's latest state.
    case context
    /// The last delivered state, read when the app starts.
    case storedContext
    /// The fast lane of a changed dose. It queues, so it can arrive late.
    case faceUpdate
}

public extension WatchSnapshot {
    /// Whether this snapshot replaces `current`. A late one never brings an
    /// older state back, and one of another account (or after a sign-out)
    /// never comes in through the fast lane.
    func replaces(_ current: WatchSnapshot, via channel: WatchSnapshotChannel) -> Bool {
        switch channel {
        case .context: true
        case .storedContext: ownerHash != current.ownerHash || isCleared || generatedAt >= current.generatedAt
        case .faceUpdate: ownerHash != nil && ownerHash == current.ownerHash && generatedAt > current.generatedAt
        }
    }
}

// MARK: - When a value is from

/// The day beside a value, for the moment it is drawn for. "5 minutes ago"
/// froze on the face, because a widget is drawn ahead of time (F13).
public enum WatchValueDate {
    /// "19:40" today, "Yesterday 19:40", "Dec 21" before that.
    public static func text(
        _ date: Date, at now: Date, calendar: Calendar = .current, locale: Locale = .autoupdatingCurrent
    ) -> String {
        let date = min(date, now)
        let days = daysBetween(date, now, calendar)
        guard days <= 1 else { return formatted(date, template: "MMMd", calendar, locale) }
        let formatter = dateFormatter(calendar, locale)
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        let time = formatter.string(from: date)
        guard days == 1 else { return time }
        let relative = RelativeDateTimeFormatter()
        relative.locale = locale
        relative.calendar = calendar
        relative.dateTimeStyle = .named
        relative.formattingContext = .beginningOfSentence
        return "\(relative.localizedString(from: DateComponents(day: -1))) \(time)"
    }

    /// The day of a score that is not from today, short: "Mon" within a
    /// week, "12/14" before. `nil` for one from today.
    public static func shortDay(
        _ date: Date, at now: Date, calendar: Calendar = .current, locale: Locale = .autoupdatingCurrent
    ) -> String? {
        let days = daysBetween(date, now, calendar)
        guard days >= 1 else { return nil }
        return formatted(date, template: days < 7 ? "EEE" : "Md", calendar, locale)
    }

    /// The moment these texts change: the next local midnight.
    public static func nextChange(after now: Date, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(86400)
    }

    private static func daysBetween(_ date: Date, _ now: Date, _ calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
    }

    private static func dateFormatter(_ calendar: Calendar, _ locale: Locale) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        return formatter
    }

    private static func formatted(_ date: Date, template: String, _ calendar: Calendar, _ locale: Locale) -> String {
        let formatter = dateFormatter(calendar, locale)
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }
}
