import Foundation

/// The workouts page's summary choice from `GET /api/settings/module-list-layout`
/// (`lists.workouts`, server 1.50.0, key `settings.workouts-summary-layout`,
/// #203): whether the page shows its summary and in which measure. Both
/// are the person's own and shared with the web.
public struct WorkoutsSummaryLayout: Sendable, Equatable {
    /// `summaryMeasure`: what the summary counts.
    public enum Measure: String, Sendable, Equatable, CaseIterable, TolerantServerEnum {
        case steps
        case activeMinutes
        case load
        case unknown = "__UNKNOWN__"

        public static let unknownFallback = Measure.unknown
        public static let wireVocabulary: StaticString = "module list summaryMeasure"

        /// The measures a person can choose, in the server's fixed order.
        public static let choices: [Measure] = [.steps, .activeMinutes, .load]
    }

    /// `summary`: shown unless the person turned it off (server default true).
    public let summary: Bool
    /// `summaryMeasure`, server default `steps`.
    public let measure: Measure

    public static let `default` = WorkoutsSummaryLayout(summary: true, measure: .steps)

    public init(summary: Bool, measure: Measure) {
        self.summary = summary
        self.measure = measure
    }

    /// The measure the summary shows: the chosen one while the account has
    /// data for it, otherwise the first it has (the server rule). nil when
    /// the account has none of the three.
    public func shownMeasure(available: ActivityCalendarSummary.Available) -> Measure? {
        let have = Measure.choices.filter { available.has($0) }
        return have.contains(measure) ? measure : have.first
    }
}

/// `data` of `GET /api/settings/module-list-layout`: only `lists.workouts`
/// is read here (the labs list keeps ``ModuleListLayoutResponse``). nil when
/// the server does not know the list.
public struct WorkoutsListLayoutResponse: Decodable, Sendable, Equatable {
    public let workouts: WorkoutsSummaryLayout?

    private enum CodingKeys: String, CodingKey {
        case lists
    }

    private enum ListKeys: String, CodingKey {
        case workouts
    }

    private enum WorkoutsKeys: String, CodingKey {
        case summary, summaryMeasure
    }

    public init(workouts: WorkoutsSummaryLayout?) {
        self.workouts = workouts
    }

    /// Tolerant: a missing or mistyped field falls back to the server
    /// default, an unknown measure to `steps`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let lists = try? c.nestedContainer(keyedBy: ListKeys.self, forKey: .lists),
              let list = try? lists.nestedContainer(keyedBy: WorkoutsKeys.self, forKey: .workouts) else
        {
            workouts = nil
            return
        }
        let summary = (try? list.decodeIfPresent(Bool.self, forKey: .summary)) ?? true
        let measure = (try? list.decodeIfPresent(WorkoutsSummaryLayout.Measure.self, forKey: .summaryMeasure)) ?? .steps
        workouts = WorkoutsSummaryLayout(summary: summary, measure: measure == .unknown ? .steps : measure)
    }
}

/// The body of `PUT /api/settings/module-list-layout` for the workouts list.
/// Only the fields a person changed go out; the server keeps the rest
/// (preserve-when-absent). Built only while `settings.workouts-summary-layout`
/// is listed: an older server refuses the list and the keys.
public struct WorkoutsListLayoutPut: Encodable, Sendable, Equatable {
    public let version = 1
    public let list = "workouts"
    public let summary: Bool?
    public let summaryMeasure: String?

    public init(summary: Bool? = nil, summaryMeasure: WorkoutsSummaryLayout.Measure? = nil) {
        self.summary = summary
        self.summaryMeasure = summaryMeasure.flatMap { $0 == .unknown ? nil : $0.rawValue }
    }

    private enum CodingKeys: String, CodingKey {
        case version, list, summary, summaryMeasure
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(list, forKey: .list)
        try c.encodeIfPresent(summary, forKey: .summary)
        try c.encodeIfPresent(summaryMeasure, forKey: .summaryMeasure)
    }
}

/// The part of `GET /api/activity/calendar` (`period=month`) the workouts
/// summary reads: the period, what the account has data for and the period
/// figures with their `change` (server 1.50.0, key `activity.calendar-change`).
/// The app draws these figures and computes none of them.
public struct ActivityCalendarSummary: Decodable, Sendable, Equatable {
    public struct Available: Decodable, Sendable, Equatable {
        public let steps: Bool
        public let activeMinutes: Bool
        public let load: Bool

        public init(steps: Bool, activeMinutes: Bool, load: Bool) {
            self.steps = steps
            self.activeMinutes = activeMinutes
            self.load = load
        }

        private enum CodingKeys: String, CodingKey {
            case steps, activeMinutes, load
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            steps = (try? c.decodeIfPresent(Bool.self, forKey: .steps)) == true
            activeMinutes = (try? c.decodeIfPresent(Bool.self, forKey: .activeMinutes)) == true
            load = (try? c.decodeIfPresent(Bool.self, forKey: .load)) == true
        }

        public func has(_ measure: WorkoutsSummaryLayout.Measure) -> Bool {
            switch measure {
            case .steps: steps
            case .activeMinutes: activeMinutes
            case .load: load
            case .unknown: false
            }
        }
    }

    /// One `ActivityPeriodComparison`: only the two fields the card shows.
    public struct Comparison: Decodable, Sendable, Equatable {
        /// The period so far: a total (steps, active minutes) or a mean (load).
        public let value: Double?
        /// `completedValue` against `usualToDate` as a signed fraction
        /// (0.18 = 18 % above the usual). nil while the server has none, and
        /// on a server without `activity.calendar-change`.
        public let change: Double?

        public init(value: Double?, change: Double?) {
            self.value = value
            self.change = change
        }

        private enum CodingKeys: String, CodingKey {
            case value, change
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            value = try? c.decodeIfPresent(Double.self, forKey: .value)
            change = try? c.decodeIfPresent(Double.self, forKey: .change)
        }
    }

    public struct Figures: Decodable, Sendable, Equatable {
        public let steps: Comparison?
        public let activeMinutes: Comparison?
        public let load: Comparison?

        public init(steps: Comparison?, activeMinutes: Comparison?, load: Comparison?) {
            self.steps = steps
            self.activeMinutes = activeMinutes
            self.load = load
        }

        private enum CodingKeys: String, CodingKey {
            case steps, activeMinutes, load
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            steps = try? c.decodeIfPresent(Comparison.self, forKey: .steps)
            activeMinutes = try? c.decodeIfPresent(Comparison.self, forKey: .activeMinutes)
            load = try? c.decodeIfPresent(Comparison.self, forKey: .load)
        }

        public func comparison(_ measure: WorkoutsSummaryLayout.Measure) -> Comparison? {
            switch measure {
            case .steps: steps
            case .activeMinutes: activeMinutes
            case .load: load
            case .unknown: nil
            }
        }
    }

    /// `start` of the period (`YYYY-MM-DD`, the person's day).
    public let start: String
    public let available: Available
    public let summary: Figures

    public init(start: String, available: Available, summary: Figures) {
        self.start = start
        self.available = available
        self.summary = summary
    }
}
