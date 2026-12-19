import Foundation

/// **The own night rating against a server 1.51** (#236, feature
/// `sleep.night-rating`). Under `-uitest-sleep-rating` the fixture server
/// answers:
/// - `GET /api/sleep/night` (with or without `date`): a measured night for
///   every wake day up to today; the night before last is rated "good"
///   (``ratedDayOffset``), last night is not;
/// - `PUT /api/sleep/rating`: `201`, as for a first rating;
/// - the `sleep_rating` ask on the start page (``askJSON``), which the
///   ask-card overlay adds to its digest.
/// The demonstration keeps a rating made in it for the session
/// (`DemoWorld`). Dates are relative to today; invented values only.
enum SleepRatingFixtures {
    static let argument = "-uitest-sleep-rating"

    static var isActive: Bool {
        FixtureSwitches.arguments.contains(argument)
    }

    /// The rated night, in days before today, and its level.
    static let ratedDayOffset = -1
    static let ratedLevel = 4

    static func response(for request: URLRequest) -> (status: Int, body: Data)? {
        guard isActive, let url = request.url else { return nil }
        switch (request.httpMethod ?? "GET", url.path) {
        case ("GET", "/api/sleep/night"):
            let date = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "date" }?.value
            let offset = date.flatMap(dayOffset(of:)) ?? 0
            guard offset <= 0 else {
                return (200, Data(#"{"data":{"night":null,"main":null,"naps":[],"overlays":null,"rating":null},"error":null}"#.utf8))
            }
            let rating = offset == ratedDayOffset ? "\(ratedLevel)" : "null"
            return (200, Data(#"{"data":\#(night(offset: offset, rating: rating)),"error":null}"#.utf8))
        case ("PUT", "/api/sleep/rating"):
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            let date = body?["date"] as? String ?? dayKey(0)
            let rating = body?["rating"] as? Int ?? 3
            return (201, Data(#"{"data":{"date":"\#(date)","rating":\#(rating)},"error":null}"#.utf8))
        default:
            return nil
        }
    }

    /// Last night's ask, as the server words it in German (`Letzte Nacht`,
    /// the time asleep); the ask-card overlay translates it with the rest.
    static var askJSON: String {
        let today = dayKey(0)
        return #"""
        {"kind":"sleep_rating","tier":"due","itemKey":"sleep_rating:\#(today)","title":"Letzte Nacht","body":"6 Std. 25 Min.",
         "subject":null,"actions":[{"labelKey":"daily.action.rate","intent":"sleep.rate"},
         {"labelKey":"daily.action.later","intent":"ask.later:ask-later:\#(today):sleep_rating:\#(today)"}],
         "learnMore":null}
        """#
    }

    // MARK: - The night

    /// A measured night ending on the wake day `offset` days from today:
    /// in bed 23:05 to 06:40, four short cycles.
    static func night(offset: Int, rating: String) -> String {
        let start = date(offset - 1, 23, 5)
        let segments = [
            ("CORE", 0, 35), ("DEEP", 35, 60), ("CORE", 95, 55), ("REM", 150, 30), ("AWAKE", 180, 5),
            ("CORE", 185, 75), ("DEEP", 260, 30), ("CORE", 290, 70), ("REM", 360, 45), ("CORE", 405, 50)
        ].map { stage, from, minutes in
            #"{"stage":"\#(stage)","start":"\#(iso(start, plus: from))","end":"\#(iso(start, plus: from + minutes))","minutes":\#(minutes)}"#
        }
        return #"{"night":"\#(dayKey(offset))","main":{"night":"\#(dayKey(offset))","source":"APPLE_HEALTH","#
            + #""start":"\#(iso(start, plus: 0))","end":"\#(iso(start, plus: 455))","asleepMinutes":450,"#
            + #""inBedMinutes":455,"awakeMinutes":5,"awakenings":1,"reconstructed":false,"#
            + #""stages":{"CORE":285,"DEEP":90,"REM":75,"AWAKE":5},"segments":[\#(segments.joined(separator: ","))]},"#
            + #""naps":[],"overlays":null,"rating":\#(rating)}"#
    }

    // MARK: - Time

    private static let calendar = Calendar.current

    private static func date(_ dayOffset: Int, _ hour: Int, _ minute: Int) -> Date {
        let day = calendar.date(byAdding: .day, value: dayOffset, to: calendar.startOfDay(for: .now)) ?? .now
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
    }

    private static func iso(_ date: Date, plus minutes: Int) -> String {
        ISO8601DateFormatter().string(from: date.addingTimeInterval(TimeInterval(minutes * 60)))
    }

    static func dayKey(_ offset: Int) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date(offset, 12, 0))
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// How many days `key` lies from today; `nil` for a key that is no day.
    static func dayOffset(of key: String) -> Int? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3,
              let day = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return nil }
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: .now), to: day).day
    }
}
