import Foundation

// **The score page "Verlauf"** (concept C, feature `insights.score-detail-v2`,
// server 1.50, contract in healthlog-ios-#203 of 29 Nov 2026,
// `ScoreDetail` in the server's `docs/api/openapi.yaml`).
//
// `GET /api/insights/derived?metric=READINESS|SLEEP_SCORE|HEALTH_SCORE|
// STRESS_SCORE|STRAIN_SCORE[&day=YYYY-MM-DD]` carries `detail`: one page
// for one day, resolved on the server. The single route only, never the
// batch. The app formats these values and works nothing out: no usual, no
// mean, no band of its own.
//
// Every type here decodes without ever throwing: a field of the wrong shape
// reads as absent and never costs the page it hangs on.

/// One page of a score for one day: `detail` on the single derived route.
public struct ScoreDetail: Decodable, Sendable, Equatable {
    /// What a part was scored from: `{ value, unit, asOf, label }`.
    public struct Observed: Decodable, Sendable, Equatable {
        public let value: Double?
        /// A unit token: `bpm`, `ms`, `breaths/min`, `score`, `min`
        /// (a duration), `%`, `clock` (minutes after local midnight),
        /// `sd-min` (± minutes), and the pillars' own (`mmHg`, `mmol/L`,
        /// `mg/dL`, `steps/day`, `min/night`, `ratio`).
        public let unit: String?
        public let asOf: String?
        /// Set where one number cannot say the reading (a blood pressure
        /// pair, a lipid panel, a questionnaire total); shown as given.
        public let label: String?

        public init(value: Double?, unit: String?, asOf: String? = nil, label: String? = nil) {
            self.value = value
            self.unit = unit
            self.asOf = asOf
            self.label = label
        }

        private enum CodingKeys: String, CodingKey { case value, unit, asOf, label }

        public init(from decoder: Decoder) throws {
            let c = try? decoder.container(keyedBy: CodingKeys.self)
            value = try? c?.decodeIfPresent(Double.self, forKey: .value)
            unit = try? c?.decodeIfPresent(String.self, forKey: .unit)
            asOf = try? c?.decodeIfPresent(String.self, forKey: .asOf)
            label = try? c?.decodeIfPresent(String.self, forKey: .label)
        }
    }

    /// One part of the day's score, heaviest first.
    public struct Component: Decodable, Sendable, Equatable, Identifiable {
        public let key: String
        /// The part's own 0 to 100 that day.
        public let value: Double?
        /// Its weight that day, 0 to 1; `nil` when not known for a past day.
        public let weight: Double?
        public let observed: Observed?
        /// The person's usual, in the unit of `observed`.
        public let usual: Double?
        /// The web path of the part's own page; the app maps it to its screen.
        public let valuesRoute: String?
        /// The part's name in the answer's language (server 1.51).
        public let label: String?

        public var id: String {
            key
        }

        public init(
            key: String,
            value: Double?,
            weight: Double? = nil,
            observed: Observed? = nil,
            usual: Double? = nil,
            valuesRoute: String? = nil,
            label: String? = nil
        ) {
            self.key = key
            self.value = value
            self.weight = weight
            self.observed = observed
            self.usual = usual
            self.valuesRoute = valuesRoute
            self.label = label
        }

        private enum CodingKeys: String, CodingKey { case key, value, weight, observed, usual, valuesRoute, label }
        private struct Usual: Decodable { let value: Double? }

        public init(from decoder: Decoder) throws {
            let c = try? decoder.container(keyedBy: CodingKeys.self)
            key = (try? c?.decodeIfPresent(String.self, forKey: .key)) ?? ""
            value = try? c?.decodeIfPresent(Double.self, forKey: .value)
            weight = try? c?.decodeIfPresent(Double.self, forKey: .weight)
            observed = try? c?.decodeIfPresent(Observed.self, forKey: .observed)
            usual = (try? c?.decodeIfPresent(Usual.self, forKey: .usual))?.value
            valuesRoute = try? c?.decodeIfPresent(String.self, forKey: .valuesRoute)
            label = try? c?.decodeIfPresent(String.self, forKey: .label)
        }
    }

    public let metric: String
    /// The day the page describes: the `day` asked for, else the newest
    /// scored day, else today.
    public let day: String
    /// The reader's local today, the last day the picker reaches.
    public let today: String
    /// The day's score, the same number as its bar; `nil` without one.
    public let score: Double?
    /// The day's band; `nil` without a score and for a device's own number.
    public let band: String?
    /// Parts that counted that day, of the parts the score knows.
    public let present: Int
    public let required: Int
    /// The mean of the window's daily values.
    public let mean30: Double?
    /// The health score's pillars held back that day for safety
    /// signposting; empty for every other score and day.
    public let withheld: [String]
    public let components: [Component]
    /// The window's daily values, oldest first; a day without a score is absent.
    public let days: [ScoreDayPoint]
    public let method: ScoreMethod

    public init(
        metric: String,
        day: String,
        today: String,
        score: Double?,
        band: String?,
        present: Int = 0,
        required: Int = 0,
        mean30: Double? = nil,
        withheld: [String] = [],
        components: [Component] = [],
        days: [ScoreDayPoint] = [],
        method: ScoreMethod = ScoreMethod()
    ) {
        self.metric = metric
        self.day = day
        self.today = today
        self.score = score
        self.band = band
        self.present = present
        self.required = required
        self.mean30 = mean30
        self.withheld = withheld
        self.components = components
        self.days = days
        self.method = method
    }

    private enum CodingKeys: String, CodingKey {
        case metric, day, today, score, band, coverage, comparison, withheld, components, days, method
    }

    private struct Coverage: Decodable {
        let present: Int?
        let required: Int?
    }

    private struct Comparison: Decodable {
        let mean30: Double?
    }

    private struct Day: Decodable {
        let day: String?
        let value: Double?

        private enum CodingKeys: String, CodingKey { case day, value }

        init(from decoder: Decoder) throws {
            let c = try? decoder.container(keyedBy: CodingKeys.self)
            day = try? c?.decodeIfPresent(String.self, forKey: .day)
            value = try? c?.decodeIfPresent(Double.self, forKey: .value)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        metric = (try? c.decodeIfPresent(String.self, forKey: .metric)) ?? ""
        day = try c.decode(String.self, forKey: .day)
        today = (try? c.decodeIfPresent(String.self, forKey: .today)) ?? day
        score = try? c.decodeIfPresent(Double.self, forKey: .score)
        band = try? c.decodeIfPresent(String.self, forKey: .band)
        let coverage = try? c.decodeIfPresent(Coverage.self, forKey: .coverage)
        present = coverage?.present ?? 0
        required = coverage?.required ?? 0
        mean30 = (try? c.decodeIfPresent(Comparison.self, forKey: .comparison))?.mean30
        withheld = (try? c.decodeIfPresent([String].self, forKey: .withheld)) ?? []
        components = ((try? c.decodeIfPresent([Component].self, forKey: .components)) ?? []).filter { !$0.key.isEmpty }
        days = ((try? c.decodeIfPresent([Day].self, forKey: .days)) ?? []).compactMap { point in
            guard let day = point.day, let value = point.value else { return nil }
            return ScoreDayPoint(day: day, value: value)
        }
        method = (try? c.decodeIfPresent(ScoreMethod.self, forKey: .method)) ?? ScoreMethod()
    }
}

/// The single route's answer as the page reads it: `detail` alone. The rest
/// of the envelope is the derived metric the tile already has.
struct ScoreDetailEnvelope: Decodable, Sendable {
    let detail: ScoreDetail?

    private enum CodingKeys: String, CodingKey { case detail }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        detail = try? c.decodeIfPresent(ScoreDetail.self, forKey: .detail)
    }
}

/// How a score is made, as the criteria rows of "Berechnung":
/// `method { origin, inputs[], criteria[], minimum, standard }`.
public struct ScoreMethod: Decodable, Sendable, Equatable {
    /// What a part reads: the latest `count` days or nights, against a
    /// baseline of `against` days where it is scored against the usual.
    public struct Window: Decodable, Sendable, Equatable {
        /// `day` | `night`.
        public let unit: String
        public let count: Int
        public let against: Int?

        public init(unit: String, count: Int, against: Int? = nil) {
            self.unit = unit
            self.count = count
            self.against = against
        }
    }

    public struct Input: Decodable, Sendable, Equatable {
        public let key: String
        /// The base weight, 0 to 1; `nil` where the parts are not weighted.
        public let weight: Double?
        public let window: Window?
        /// The input's name in the answer's language (server 1.51).
        public let label: String?

        public init(key: String, weight: Double? = nil, window: Window? = nil, label: String? = nil) {
            self.key = key
            self.weight = weight
            self.window = window
            self.label = label
        }

        private enum CodingKeys: String, CodingKey { case key, weight, window, label }

        public init(from decoder: Decoder) throws {
            let c = try? decoder.container(keyedBy: CodingKeys.self)
            key = (try? c?.decodeIfPresent(String.self, forKey: .key)) ?? ""
            weight = try? c?.decodeIfPresent(Double.self, forKey: .weight)
            window = try? c?.decodeIfPresent(Window.self, forKey: .window)
            label = try? c?.decodeIfPresent(String.self, forKey: .label)
        }
    }

    /// One band of the score: `{ range { min, max }, band }`, best first.
    public struct Criterion: Decodable, Sendable, Equatable {
        public let min: Double
        public let max: Double
        /// `green` | `yellow` | `red`.
        public let band: String

        public init(min: Double, max: Double, band: String) {
            self.min = min
            self.max = max
            self.band = band
        }

        private enum CodingKeys: String, CodingKey { case range, band }
        private struct Range: Decodable {
            let min: Double
            let max: Double
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let range = try c.decode(Range.self, forKey: .range)
            min = range.min
            max = range.max
            band = try c.decode(String.self, forKey: .band)
        }

        /// The band of a part's 0 to 100 among the score's criteria: the
        /// served band whose range holds the number as the row shows it,
        /// whole points. `nil` where none holds it. The ranges are the
        /// server's; the app sets no threshold.
        public static func band(of value: Double, in criteria: [Criterion]) -> String? {
            let shown = value.rounded()
            return criteria.first { shown >= $0.min && shown <= $0.max }?.band
        }
    }

    public struct Minimum: Decodable, Sendable, Equatable {
        public let count: Int
        public let of: Int

        public init(count: Int, of: Int) {
            self.count = count
            self.of = of
        }
    }

    public struct Standard: Decodable, Sendable, Equatable {
        public let name: String
        public let url: String

        public init(name: String, url: String) {
            self.name = name
            self.url = url
        }
    }

    /// `computed` | `estimate` | `device`.
    public let origin: String?
    public let inputs: [Input]
    /// Best first; empty for a device's number.
    public let criteria: [Criterion]
    public let minimum: Minimum?
    public let standard: Standard?

    public init(
        origin: String? = nil,
        inputs: [Input] = [],
        criteria: [Criterion] = [],
        minimum: Minimum? = nil,
        standard: Standard? = nil
    ) {
        self.origin = origin
        self.inputs = inputs
        self.criteria = criteria
        self.minimum = minimum
        self.standard = standard
    }

    private enum CodingKeys: String, CodingKey { case origin, inputs, criteria, minimum, standard }

    /// One criterion the build cannot read costs that row, never the method.
    private struct Lenient<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws {
            value = try? T(from: decoder)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        origin = try? c?.decodeIfPresent(String.self, forKey: .origin)
        inputs = (try? c?.decodeIfPresent([Input].self, forKey: .inputs))?.filter { !$0.key.isEmpty } ?? []
        criteria = ((try? c?.decodeIfPresent([Lenient<Criterion>].self, forKey: .criteria)) ?? []).compactMap(\.value)
        minimum = try? c?.decodeIfPresent(Minimum.self, forKey: .minimum)
        standard = try? c?.decodeIfPresent(Standard.self, forKey: .standard)
    }
}

/// One stored day of a score's course (`GET /api/insights/score-history`,
/// `days[]` of a page).
public struct ScoreDayPoint: Sendable, Equatable, Hashable {
    /// The local day, `YYYY-MM-DD`.
    public let day: String
    public let value: Double

    public init(day: String, value: Double) {
        self.day = day
        self.value = value
    }
}

extension ScoreHistoryEnvelope {
    /// The stored days in day order, oldest first, whatever order the wire had.
    var dayPoints: [ScoreDayPoint] {
        points.sorted { $0.day < $1.day }.map { ScoreDayPoint(day: $0.day, value: $0.value) }
    }
}
