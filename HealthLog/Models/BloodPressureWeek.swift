import Foundation

/// **The guided home blood pressure week** (#308): `week` on
/// `GET /api/measurements/blood-pressure/home-week`, behind
/// ``ServerFeatureKey/bloodPressureWeek``.
///
/// Every figure is the server's. It decides which reading counts, forms the
/// means and names the value they stand beside; the app draws what it gets
/// and computes no mean, no share and no comparison.
///
/// This file is the one place that knows the contract's field names (server
/// 1.51.0). A state this build does not know reads as "still to come", a reason
/// it does not know as "does not count", so the server may add either.
public struct BloodPressureWeek: Decodable, Sendable, Equatable, Identifiable {
    public enum Status: String, Decodable, Sendable {
        case active, completed, cancelled

        /// An unknown status shows nothing, like a week that was ended.
        public init(from decoder: Decoder) throws {
            self = try Self(rawValue: decoder.singleValueContainer().decode(String.self)) ?? .cancelled
        }
    }

    /// The half of a day a pair of readings belongs to.
    public enum Part: String, Decodable, Sendable, CaseIterable {
        case morning, evening
    }

    public struct Slot: Decodable, Sendable, Equatable {
        public enum State: String, Decodable, Sendable, CaseIterable {
            case upcoming, open, one, complete, missed

            public init(from decoder: Decoder) throws {
                self = try Self(rawValue: decoder.singleValueContainer().decode(String.self)) ?? .upcoming
            }
        }

        public let state: State
        public let readings: [Reading]

        public init(state: State, readings: [Reading] = []) {
            self.state = state
            self.readings = readings
        }
    }

    public struct Reading: Decodable, Sendable, Equatable, Identifiable {
        /// Why a reading does not count.
        public enum Reason: String, Decodable, Sendable, CaseIterable {
            case dayOne = "day_one"
            case extra
            case tooClose = "too_close"
            case outsidePair = "outside_pair"
            /// From a device without a cuff; never a reading typed in by hand.
            case cuffless
            /// Another source counts in this morning or evening.
            case duplicate
            /// A reason of a newer server.
            case other

            public init(from decoder: Decoder) throws {
                self = try Self(rawValue: decoder.singleValueContainer().decode(String.self)) ?? .other
            }
        }

        public let id: String
        public let at: Date
        public let systolic: Int
        public let diastolic: Int
        public let pulse: Int?
        public let counted: Bool
        public let reason: Reason?

        private enum CodingKeys: String, CodingKey {
            case id = "measurementId"
            case at, systolic, diastolic, pulse, counted, reason
        }
    }

    public struct Day: Decodable, Sendable, Equatable, Identifiable {
        /// The local day, `YYYY-MM-DD`.
        public let day: String
        public let dayIndex: Int
        public let morning: Slot
        public let evening: Slot

        public var id: Int {
            dayIndex
        }

        public init(day: String, dayIndex: Int, morning: Slot, evening: Slot) {
            self.day = day
            self.dayIndex = dayIndex
            self.morning = morning
            self.evening = evening
        }

        public func slot(_ part: Part) -> Slot {
            part == .morning ? morning : evening
        }
    }

    public struct Progress: Decodable, Sendable, Equatable {
        public let countedReadings: Int
        public let plannedReadings: Int
    }

    /// A mean in whole mmHg; `nil` while too few readings count.
    public struct Mean: Decodable, Sendable, Equatable {
        public let systolic: Int?
        public let diastolic: Int?
        /// The counted readings behind it.
        public let count: Int?
    }

    public struct Reference: Decodable, Sendable, Equatable {
        public let systolic: Int
        public let diastolic: Int
        /// The server's checked source for the value. Without one the app
        /// knows, the value is not shown.
        public let citationId: String?
    }

    public struct Summary: Decodable, Sendable, Equatable {
        public let overall: Mean
        public let morning: Mean
        public let evening: Mean
        public let pulse: Int?
        public let minReadings: Int
        /// As many are needed in the mornings and again in the evenings.
        public let minPartReadings: Int?
        public let reference: Reference?
    }

    /// The second reading of a pair is due.
    public struct NextStep: Decodable, Sendable, Equatable {
        static let secondReading = "second_reading"

        public let kind: String
        public let slot: Part
        public let after: Date
        /// Until when a second reading still makes the pair.
        public let until: Date?

        public init(slot: Part, after: Date, until: Date?) {
            kind = Self.secondReading
            self.slot = slot
            self.after = after
            self.until = until
        }
    }

    public let id: String
    public let status: Status
    public let plannedDays: Int
    /// 1 to 7 while the week runs, `nil` before its first day and after. It
    /// moves at 04:00 and stays 7 in the night after the last day.
    public let dayIndexToday: Int?
    /// The zone the week was started in; its times are read there.
    public let timeZone: String
    public let days: [Day]
    public let progress: Progress
    public let summary: Summary
    /// `nil` also for a step of a newer server this build does not know.
    public let nextStep: NextStep?

    private enum CodingKeys: String, CodingKey {
        case id, status, plannedDays, dayIndexToday, timeZone, days, progress, summary, nextStep
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        status = try c.decode(Status.self, forKey: .status)
        plannedDays = try c.decode(Int.self, forKey: .plannedDays)
        dayIndexToday = try c.decodeIfPresent(Int.self, forKey: .dayIndexToday)
        timeZone = try c.decodeIfPresent(String.self, forKey: .timeZone) ?? ""
        days = try c.decode([Day].self, forKey: .days)
        progress = try c.decode(Progress.self, forKey: .progress)
        summary = try c.decode(Summary.self, forKey: .summary)
        nextStep = (try? c.decodeIfPresent(NextStep.self, forKey: .nextStep))
            .flatMap { $0.kind == NextStep.secondReading ? $0 : nil }
    }

    /// Running or finished; an ended week shows nowhere.
    public var isShown: Bool {
        status != .cancelled
    }

    /// The day the running week stands on, `nil` before it begins. An answer
    /// without `dayIndexToday` stands on the last day that has begun.
    public var currentDay: Int? {
        guard status == .active else { return nil }
        return dayIndexToday ?? days.last { $0.morning.state != .upcoming || $0.evening.state != .upcoming }?.dayIndex
    }

    /// The step while it still helps: a step whose time has passed is not
    /// asked for, even before the next read says so.
    public func dueStep(at now: Date) -> NextStep? {
        guard status == .active, let nextStep else { return nil }
        if let until = nextStep.until, until <= now { return nil }
        return nextStep
    }

    /// Whether any reading fell into the week, counted or not.
    public var hasReadings: Bool {
        days.contains { !$0.morning.readings.isEmpty || !$0.evening.readings.isEmpty }
    }
}

/// `data` of the three week routes.
struct BloodPressureWeekEnvelope: Decodable {
    let week: BloodPressureWeek?
}

/// The body of the start (`POST …/home-week`).
public struct BloodPressureWeekStart: Encodable, Sendable, Equatable {
    public enum FirstDay: String, Encodable, Sendable, CaseIterable {
        case today, tomorrow
    }

    /// The hours the server takes for the two reminders.
    public static let morningHours = Array(4 ... 11)
    public static let eveningHours = Array(18 ... 23)
    /// The hour a day of the week begins at, as its windows do.
    static let dayBegins = 4

    public var startDay: FirstDay = .today
    public var morningHour = 7
    public var eveningHour = 19
    public var reminders = true

    public init() {}
}
