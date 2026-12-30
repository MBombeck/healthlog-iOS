import Foundation

// MARK: - The dose widget over time (#366)

/// What the dose complication shows from ``date`` on.
public struct WatchDoseFrame: Sendable, Equatable {
    public internal(set) var date: Date
    public let glance: WatchSnapshot.DoseGlance
    /// The day's count, `nil` when the snapshot's is of an earlier day.
    public let counts: Counts?
    /// A tap waits for the phone's answer.
    public let isSending: Bool
    /// One has waited too long for it.
    public let isUnsure: Bool
    /// The face shows a neutral label in the place of the medication
    /// (``WatchSnapshot/hidesMedicationNames``).
    public var hidesName = false
    /// #368 — every open dose at the time of ``dose``, that one first.
    public var group: [WatchSnapshot.Dose] = []
    /// A due dose whose state is from long before its time. It is named with
    /// that time, never as open and never as done.
    public var remembered: Remembered?
    /// The first dose of the next day, once this one asks for nothing.
    public var later: WatchSnapshot.Dose?
    /// ``dose`` alone is due and its state is fresh enough to take it here.
    public var isTakeable = false

    public struct Counts: Sendable, Equatable {
        public let taken: Int
        public let scheduled: Int
    }

    public struct Remembered: Sendable, Equatable {
        public let dose: WatchSnapshot.Dose
        /// `nil` when the phone knows the dose from the plan alone.
        public let asOf: Date?
    }

    /// The dose named, `nil` when none is.
    public var dose: WatchSnapshot.Dose? {
        if case let .dose(dose) = glance { return dose }
        return nil
    }

    /// The same picture from another moment on.
    func dated(_ date: Date) -> WatchDoseFrame {
        var frame = self
        frame.date = date
        return frame
    }

    /// Whether `other` draws the same picture. When a dose turns overdue its
    /// phase changes, not what the face says. How old a remembered state is
    /// moves with every push; ``WatchWidgetReload`` judges the age.
    func looksLike(_ other: WatchDoseFrame) -> Bool {
        guard counts == other.counts, isSending == other.isSending, isUnsure == other.isUnsure, hidesName == other.hidesName,
              isTakeable == other.isTakeable, remembered?.dose == other.remembered?.dose, later?.scheduledAt == other.later?.scheduledAt,
              group.map(\.medicationName) == other.group.map(\.medicationName) else { return false }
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
    func doseMoments(after now: Date, calendar: Calendar = .person) -> [Date] {
        let ageLimit = generatedAt.addingTimeInterval(Self.nextDoseMaxAge + 1)
        let moments = nextDoseBoundaries(after: now) + todayBoundaries(after: now, calendar: calendar) + [ageLimit]
        let end = now.addingTimeInterval(Self.doseTimelineSpan)
        return Array(Set(moments.filter { $0 > now && $0 <= end })).sorted()
    }

    func doseFrame(at date: Date, calendar: Calendar = .person, tracker: WatchDoseTracker) -> WatchDoseFrame {
        frame(
            doseGlance(now: date, calendar: calendar, tracker: tracker), at: date, calendar: calendar, tracker: tracker,
            remembered: { isRemembered($0, at: date) }
        )
    }

    /// `remembered` finds the dose to name when the glance is unknown.
    private func frame(
        _ glance: DoseGlance, at date: Date, calendar: Calendar, tracker: WatchDoseTracker, remembered: (Dose) -> Bool
    ) -> WatchDoseFrame {
        let day = doses(on: date, calendar: calendar) ?? []
        var frame = WatchDoseFrame(
            date: date,
            glance: glance,
            counts: isStaleForToday(now: date, calendar: calendar)
                ? nil : WatchDoseFrame.Counts(taken: takenCount, scheduled: scheduledCount),
            isSending: tracker.isSending(day, now: date),
            isUnsure: tracker.isUnsure(day, now: date),
            hidesName: hidesMedicationNames
        )
        switch glance {
        case let .dose(dose):
            let near = tracker.applied(to: nameableDoses(among: day, now: date, calendar: calendar))
            frame.group = Self.together(with: dose, among: near.filter { isNameable($0, at: date) })
            frame.isTakeable = frame.group.count == 1 && dose.medicationID != nil
                && date >= dose.scheduledAt.addingTimeInterval(-Dose.takeLead)
                // As fresh as it has to be once the dose is due.
                && !isDoseStateUntrusted(for: dose, now: max(date, dose.scheduledAt))
        case .unknown:
            let due = tracker.applied(to: day).filter(remembered)
            guard let dose = due.first else { break }
            let asOf = dose.asOf ?? dosesAsOf
            frame.remembered = .init(dose: dose, asOf: asOf == .distantPast ? nil : asOf)
            frame.group = Self.together(with: dose, among: due)
        case .allDone, .nothingPlanned:
            frame.later = (extras?.upcomingDoses ?? [])
                .filter { $0.isActionable && $0.scheduledAt > date && !calendar.isDate($0.scheduledAt, inSameDayAs: date) }
                .min { $0.scheduledAt < $1.scheduledAt }
        case .stillOpen, .sending: break
        }
        return frame
    }

    /// ``nextOpenDose(now:in:)`` may name `dose` at `date`.
    private func isNameable(_ dose: Dose, at date: Date) -> Bool {
        dose.isActionable && !isDoseStateUntrusted(for: dose, now: date) && date <= dose.nameableUntil
    }

    /// `dose` is in its time at `date`, and only an old state of it is known.
    private func isRemembered(_ dose: Dose, at date: Date) -> Bool {
        isDoseStateUntrusted(for: dose, now: date) && date <= dose.nameableUntil
    }

    /// `dose` first, then the others of its time.
    private static func together(with dose: Dose, among open: [Dose]) -> [Dose] {
        [dose] + open.filter { $0.id != dose.id && abs($0.scheduledAt.timeIntervalSince(dose.scheduledAt)) < 60 }
    }

    /// The dose complication's timeline. `offsets` adds moments around each
    /// dose time (the Smart Stack window).
    func doseFrames(
        from now: Date, calendar: Calendar = .person, tracker: WatchDoseTracker, offsets: [TimeInterval] = []
    ) -> [WatchDoseFrame] {
        let end = now.addingTimeInterval(Self.doseTimelineSpan)
        let extra = (doses + (extras?.upcomingDoses ?? [])).filter(\.isActionable)
            .flatMap { dose in offsets.map { dose.scheduledAt.addingTimeInterval($0) } }
            .filter { $0 > now && $0 <= end }
        let dates = Set(doseMoments(after: now, calendar: calendar) + tracker.moments(after: now) + extra).sorted()
        return ([now] + dates).map { doseFrame(at: $0, calendar: calendar, tracker: tracker) }
    }
}

// MARK: - One medication (#368)

public extension WatchSnapshot {
    /// This snapshot and the taps as a widget set to one medication sees them:
    /// its doses, counted on their own. Everything a dose widget says follows
    /// from the two, so they are only ever narrowed together: a tap on another
    /// medication would read as one left over from an earlier day.
    func showing(
        medicationID: String?, tracker: WatchDoseTracker = WatchDoseTracker()
    ) -> (snapshot: WatchSnapshot, tracker: WatchDoseTracker) {
        guard let medicationID else { return (self, tracker) }
        var mine = self
        mine.doses = doses.filter { $0.medicationID == medicationID }
        let today = mine.doses.filter { $0.isFromDayBefore != true }
        mine.scheduledCount = today.count
        mine.takenCount = today.count(where: \.isTaken)
        mine.extras?.upcomingDoses = extras?.upcomingDoses?.filter { $0.medicationID == medicationID }
        return (mine, tracker.showing(medicationID: medicationID))
    }

    /// The name of a medication a widget is set to. `nil` once the account
    /// has it no more; an older phone sends no list, and nothing is known.
    enum MedicationChoice: Sendable, Equatable {
        case known(String)
        case unknown
        case gone
    }

    func medication(_ id: String) -> MedicationChoice {
        if let name = extras?.medications?.first(where: { $0.id == id })?.name { return .known(name) }
        if let name = (doses + (extras?.upcomingDoses ?? [])).first(where: { $0.medicationID == id })?.medicationName {
            return .known(name)
        }
        return extras?.medications == nil ? .unknown : .gone
    }
}

/// Two or more open doses of one time that are due: the Watch app offers to
/// mark them together (#368).
public struct WatchDoseBundle: Sendable, Equatable {
    public let doses: [WatchSnapshot.Dose]

    /// `open` in the order of the list. A dose further ahead than the server
    /// counts as due is not among them; it is taken one by one.
    public static func bundles(of open: [WatchSnapshot.Dose], now: Date) -> [WatchDoseBundle] {
        let due = open.filter { now >= $0.scheduledAt.addingTimeInterval(-WatchSnapshot.Dose.takeLead) }
        var bundles: [[WatchSnapshot.Dose]] = []
        for dose in due {
            if let last = bundles.last?.first, abs(last.scheduledAt.timeIntervalSince(dose.scheduledAt)) < 60 {
                bundles[bundles.count - 1].append(dose)
            } else {
                bundles.append([dose])
            }
        }
        return bundles.filter { $0.count > 1 }.map(WatchDoseBundle.init)
    }
}

// MARK: - The card in the Smart Stack (#368)

/// When the card for the doses of one time is offered.
public struct WatchDoseWindow: Sendable, Equatable {
    /// The time of the doses, or the one they were put off to.
    public let time: Date
    public let interval: DateInterval
}

public extension WatchSnapshot {
    /// From half an hour before to an hour after the time of every open dose
    /// (``NextDoseRelevance`` on the phone). A dose taken or skipped here or
    /// on the phone has none, and none begins once this snapshot is too old to
    /// name a dose.
    func doseWindows(after now: Date, tracker: WatchDoseTracker) -> [WatchDoseWindow] {
        guard isModuleOn(Self.medicationsModule) else { return [] }
        let limit = generatedAt.addingTimeInterval(Self.nextDoseMaxAge)
        let times = tracker.applied(to: doses + (extras?.upcomingDoses ?? [])).filter(\.isActionable).map(\.remindedAt)
        return Set(times).sorted().compactMap { time in
            let interval = DateInterval(start: time.addingTimeInterval(-Dose.cardLead), end: time.addingTimeInterval(Dose.cardTrail))
            return interval.end > now && interval.start < limit ? WatchDoseWindow(time: time, interval: interval) : nil
        }
    }

    /// The frame of the card for the doses at `time`: these, and not the one
    /// that is next by the widget's rule. Without an open one it says what the
    /// widget says.
    ///
    /// The card is one picture, drawn before the dose is due and still there
    /// after. So the state has to hold at the time of the dose: one too old by
    /// then is named as old from the start.
    func doseFrame(at date: Date, for time: Date, calendar: Calendar = .person, tracker: WatchDoseTracker) -> WatchDoseFrame {
        let mine = tracker.applied(to: doses(on: date, calendar: calendar) ?? []).filter {
            $0.isActionable && abs($0.remindedAt.timeIntervalSince(time)) < 60 && date <= $0.nameableUntil
        }
        guard let dose = mine.first else { return doseFrame(at: date, calendar: calendar, tracker: tracker) }
        let isOld = isDoseStateUntrusted(for: dose, now: max(date, dose.scheduledAt))
        return frame(isOld ? .unknown : .dose(dose), at: date, calendar: calendar, tracker: tracker) { other in
            mine.contains { $0.id == other.id } && isDoseStateUntrusted(for: other, now: max(date, other.scheduledAt))
        }
    }

    /// The server's key of the medications module.
    static let medicationsModule = "medications"
    static let moodModule = "mood"
}

public extension WatchSnapshot.Dose {
    /// From when a dose can be taken on the watch face: the server counts it
    /// as due then (`DoseTakeRule.dueLead`), kept in step by a test.
    static let takeLead: TimeInterval = 60 * 60
    /// The window of the card (`NextDoseRelevance`), kept in step by a test.
    static let cardLead: TimeInterval = 30 * 60
    static let cardTrail: TimeInterval = 60 * 60

    /// When the wearer is reminded: its time, or the one it was put off to.
    var remindedAt: Date {
        snoozedUntil ?? scheduledAt
    }
}

// MARK: - Which widgets a change concerns

/// The watch widgets by their WidgetKit kind. The names stay, so widgets
/// already on a face survive an update.
public enum WatchWidgetKind {
    public static let nextDose = "dev.healthlog.app.watch.nextDose"
    public static let healthScore = "dev.healthlog.app.watch.healthScore"
    public static let latestMeasurement = "dev.healthlog.app.watch.latestMeasurement"
    /// #368 — the card at dose time, tied to ``nextDose``.
    public static let doseNow = "dev.healthlog.app.watch.doseNow"
    public static let overview = "dev.healthlog.app.watch.overview"

    public static let all: Set<String> = [nextDose, doseNow, healthScore, latestMeasurement, overview]
    /// The widgets that can show a dose: its own and the card, "My rings" with
    /// the ring of the medications, and "My overview" (#370).
    public static let withDoses: Set<String> = [nextDose, doseNow, healthScore, overview]
}

/// **#366 — reload only what changed.** The system grants a day's reloads
/// sparingly, and every push used to spend one for all three widgets.
public enum WatchWidgetReload {
    /// The phone widget's rule (`WidgetTimelinePolicy.needsFreshStamp`): an
    /// unchanged state still moves its age forward after this long.
    public static let stampRefreshInterval: TimeInterval = 60 * 60

    public static func kinds(from old: WatchSnapshot?, to new: WatchSnapshot, calendar: Calendar = .person) -> Set<String> {
        // In another zone every time on the face reads differently.
        guard let old, !new.isCleared, !new.endsAccount(of: old), old.timeZoneIdentifier == new.timeZoneIdentifier else {
            return WatchWidgetKind.all
        }
        var kinds: Set<String> = []
        // #369: the widget can be set to any reading, not only the last.
        if old.latestMeasurement != new.latestMeasurement || old.extras?.readings != new.extras?.readings
            || old.extras?.personal != new.extras?.personal || old.extras?.disabledModules != new.extras?.disabledModules
            || old.extras?.kindsWithoutReading != new.extras?.kindsWithoutReading
        {
            kinds.insert(WatchWidgetKind.latestMeasurement)
        }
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
        if old.extras?.rings != new.extras?.rings || old.extras?.disabledModules != new.extras?.disabledModules {
            kinds.insert(WatchWidgetKind.healthScore)
        }
        // "My overview" can show the rings, the last reading, the phone's own
        // readings and the mood of today, but no metric the person defined.
        if kinds.contains(WatchWidgetKind.healthScore) || old.latestMeasurement != new.latestMeasurement
            || old.extras?.readings != new.extras?.readings || old.recentMoodScore != new.recentMoodScore
        {
            kinds.insert(WatchWidgetKind.overview)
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
        calendar: Calendar = .person
    ) -> Bool {
        guard let old, let drawnStamp, old.snapshot.timeZoneIdentifier == new.snapshot.timeZoneIdentifier else { return true }
        // What a widget can be set to: a medication that is gone or renamed,
        // the module switched off or on.
        if old.snapshot.extras?.medications != new.snapshot.extras?.medications
            || old.snapshot.isModuleOn(WatchSnapshot.medicationsModule) != new.snapshot.isModuleOn(WatchSnapshot.medicationsModule)
        {
            return true
        }
        let stamp = new.snapshot.generatedAt
        if !calendar.isDate(drawnStamp, inSameDayAs: stamp) || abs(stamp.timeIntervalSince(drawnStamp)) >= stampRefreshInterval {
            return true
        }
        // The age alone is judged above; here both are as fresh as each other.
        var before = old.snapshot
        before.generatedAt = stamp
        let dates = [now] + before.doseMoments(after: now, calendar: calendar) + new.snapshot.doseMoments(after: now, calendar: calendar)
            + old.tracker.moments(after: now) + new.tracker.moments(after: now)
        // A widget set to one medication can change while the one for all says
        // the same: "still open", now for one dose less.
        // And a tap of an earlier day is of a medication that may have no dose
        // in the snapshot; its widget says so until the row is put away.
        let known = before.doses + new.snapshot.doses + (before.extras?.upcomingDoses ?? []) + (new.snapshot.extras?.upcomingDoses ?? [])
        let tapped = Array(old.tracker.marks.values) + Array(new.tracker.marks.values)
        let medications = Set(known.compactMap(\.medicationID) + tapped.compactMap(\.medication))
        return ([nil] + medications.map(Optional.some)).contains { medicationID in
            let was = before.showing(medicationID: medicationID, tracker: old.tracker)
            let now = new.snapshot.showing(medicationID: medicationID, tracker: new.tracker)
            return dates.contains { date in
                !was.snapshot.doseFrame(at: date, calendar: calendar, tracker: was.tracker)
                    .looksLike(now.snapshot.doseFrame(at: date, calendar: calendar, tracker: now.tracker))
            }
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
        _ date: Date, at now: Date, calendar: Calendar = .person, locale: Locale = .autoupdatingCurrent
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
        _ date: Date, at now: Date, calendar: Calendar = .person, locale: Locale = .autoupdatingCurrent
    ) -> String? {
        let days = daysBetween(date, now, calendar)
        guard days >= 1 else { return nil }
        return formatted(date, template: days < 7 ? "EEE" : "Md", calendar, locale)
    }

    /// The moment these texts change: the next local midnight.
    public static func nextChange(after now: Date, calendar: Calendar = .person) -> Date {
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
