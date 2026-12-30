import Foundation

/// One ring of the Home score row as the app last read it. Number, band and
/// words are the server's; nothing is worked out here.
public struct WidgetRingGlance: Codable, Sendable, Equatable {
    /// ``WidgetRingKind`` raw value, so a ring of a later server decodes.
    public let kindRaw: String
    public let name: String
    /// The short name the Home row shows under the ring.
    public let shortName: String
    /// What stands in the ring. `nil`: no value.
    public let value: String?
    /// The value as it is spoken ("2/3", "Day 12").
    public let spokenValue: String?
    public let fraction: Double
    /// `green`, `yellow`, `red`, or `nil` for a ring without a band.
    public let bandRaw: String?
    /// The server's one short line about the score.
    public let line: String?
    /// The server says the value rests on an earlier day.
    public let isStale: Bool
    /// The Home score row draws this ring.
    public let isOnHome: Bool
    /// When the app read it. A value is about today only on this day.
    public let readAt: Date

    public init(
        kindRaw: String,
        name: String,
        shortName: String,
        value: String?,
        spokenValue: String? = nil,
        fraction: Double,
        bandRaw: String?,
        line: String? = nil,
        isStale: Bool = false,
        isOnHome: Bool,
        readAt: Date
    ) {
        self.kindRaw = kindRaw
        self.name = name
        self.shortName = shortName
        self.value = value
        self.spokenValue = spokenValue
        self.fraction = max(0, min(1, fraction))
        self.bandRaw = bandRaw
        self.line = line
        self.isStale = isStale
        self.isOnHome = isOnHome
        self.readAt = readAt
    }

    /// The same ring apart from the time of the read. A new day counts as a
    /// change: the stamp is what tells today's value from yesterday's.
    func hasSameContent(as other: WidgetRingGlance, calendar: Calendar) -> Bool {
        kindRaw == other.kindRaw && name == other.name && shortName == other.shortName
            && value == other.value && spokenValue == other.spokenValue && fraction == other.fraction
            && bandRaw == other.bandRaw && line == other.line && isStale == other.isStale && isOnHome == other.isOnHome
            && calendar.isDate(readAt, inSameDayAs: other.readAt)
    }
}

/// The steps of the day against the person's own target range.
///
/// The total is the server's day total, never a single sample. The goal is
/// the lower end of the range in force for steps, so a range of the person's
/// own wins over the default.
public struct WidgetStepsGlance: Codable, Sendable, Equatable {
    public let total: Int
    /// `nil` or not above zero: no ring, only the number.
    public let goal: Int?
    /// Any moment of the day the total belongs to.
    public let day: Date
    /// When the app read the total.
    public let readAt: Date
    /// One total per finished day, oldest first. Today is not in it: a day
    /// that has just begun would read as a collapse every morning.
    public let trend: [WidgetSnapshot.MetricGlance.TrendPoint]

    public init(total: Int, goal: Int?, day: Date, readAt: Date, trend: [WidgetSnapshot.MetricGlance.TrendPoint] = []) {
        self.total = total
        self.goal = goal
        self.day = day
        self.readAt = readAt
        self.trend = trend
    }

    /// The goal a ring can be drawn against.
    public var ringGoal: Int? {
        goal.flatMap { $0 > 0 ? $0 : nil }
    }

    /// Full at the goal and never past it: a ring that overlaps itself is
    /// Apple's.
    public var fraction: Double {
        guard let goal = ringGoal else { return 0 }
        return max(0, min(1, Double(total) / Double(goal)))
    }

    public func isToday(_ now: Date, calendar: Calendar = .current) -> Bool {
        calendar.isDate(day, inSameDayAs: now)
    }

    func with(goal: Int?) -> WidgetStepsGlance {
        WidgetStepsGlance(total: total, goal: goal, day: day, readAt: readAt, trend: trend)
    }

    func hasSameContent(as other: WidgetStepsGlance, calendar: Calendar) -> Bool {
        total == other.total && goal == other.goal && trend == other.trend
            && calendar.isDate(day, inSameDayAs: other.day)
    }

    /// Out of the server's day series. Several rows of one day are added up;
    /// the newest day is the one shown. `nil` without a single step.
    public static func make(
        rows: [(date: Date, value: Double)],
        goal: Double?,
        now: Date,
        calendar: Calendar,
        maxPoints: Int = 14
    ) -> WidgetStepsGlance? {
        var totals: [Date: (sum: Double, at: Date)] = [:]
        for row in rows where row.value.isFinite && row.value >= 0 {
            let day = calendar.startOfDay(for: row.date)
            totals[day] = ((totals[day]?.sum ?? 0) + row.value, max(totals[day]?.at ?? row.date, row.date))
        }
        let days = totals.sorted { $0.key < $1.key }.suffix(maxPoints + 1)
        guard let last = days.last, let total = wholeSteps(last.value.sum) else { return nil }
        return WidgetStepsGlance(
            total: total,
            goal: goal.flatMap(wholeSteps),
            day: last.value.at,
            readAt: now,
            trend: days.filter { !calendar.isDate($0.key, inSameDayAs: now) }.suffix(maxPoints)
                .map { .init(date: $0.value.at, value: $0.value.sum) }
        )
    }

    private static func wholeSteps(_ value: Double) -> Int? {
        guard value.isFinite, value >= 0, value < 10_000_000 else { return nil }
        return Int(value.rounded())
    }
}

public extension WidgetSnapshot {
    /// The snapshot with other rings, steps or personal glances; everything
    /// else rides along, the time of the doses included: a new step count says
    /// nothing about them.
    func replacing(
        personalGlances: [MetricGlance]? = nil,
        rings: [WidgetRingGlance]? = nil,
        steps: WidgetStepsGlance?? = nil
    ) -> WidgetSnapshot {
        WidgetSnapshot(
            nextDose: nextDose,
            compliance: compliance,
            recentMood: recentMood,
            healthScore: healthScore,
            latestMeasurement: latestMeasurement,
            metricGlances: metricGlances,
            personalGlances: personalGlances ?? self.personalGlances,
            rings: rings ?? self.rings,
            steps: steps ?? self.steps,
            timeFormatRaw: timeFormatRaw,
            upcomingDoses: upcomingDoses,
            doseDetail: doseDetail,
            generatedAt: generatedAt,
            moodAsOf: moodAsOf
        )
    }
}
