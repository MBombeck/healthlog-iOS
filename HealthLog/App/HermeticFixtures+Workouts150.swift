#if DEBUG
    import Foundation

    /// **The workouts page on a 1.50 server, for the picture walk.**
    ///
    /// Under `-uitest-workouts150` the fixture server answers `/api/version`
    /// with the three keys of the workouts contract (#203), `GET
    /// /api/workouts` with five workouts of three sports and the first page's
    /// `sports` and `sources`, `GET /api/activity/calendar` with this month's
    /// figures and their `change`, and `GET`/`PUT
    /// /api/settings/module-list-layout` with the `workouts` list (a PUT is
    /// kept for the run). With `-uitest-workouts150-nokeys` the same rows come
    /// from a server without the keys: no vocabulary, no summary. Everything
    /// is invented; no value of any real person appears here.
    enum Workouts150Fixtures {
        static let argument = "-uitest-workouts150"
        static let noKeysArgument = "-uitest-workouts150-nokeys"

        static var isActive: Bool {
            ProcessInfo.processInfo.arguments.contains(argument)
        }

        static var hasKeys: Bool {
            !ProcessInfo.processInfo.arguments.contains(noKeysArgument)
        }

        static func response(for request: URLRequest) -> (status: Int, body: Data)? {
            guard isActive, let url = request.url else { return nil }
            let method = request.httpMethod ?? "GET"
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            switch (method, url.path) {
            case ("GET", "/api/version"):
                let keys = hasKeys
                    ? #"["workouts.list-vocabulary","activity.calendar-change","settings.workouts-summary-layout"]"#
                    : "[]"
                return envelope(#"{"version":"\#(hasKeys ? "1.50.0" : "1.49.0")","features":\#(keys)}"#)
            case ("GET", "/api/workouts"):
                return envelope(list(query: query))
            case ("GET", "/api/activity/calendar") where hasKeys:
                return envelope(calendar)
            case ("GET", "/api/settings/module-list-layout") where hasKeys:
                return envelope(layoutJSON)
            case ("PUT", "/api/settings/module-list-layout") where hasKeys:
                store.apply(body(of: request))
                return envelope(layoutJSON)
            default:
                return nil
            }
        }

        // MARK: - Workouts

        private struct Row {
            let id: String
            let sport: String
            let daysAgo: Int
            let minutes: Int
            let metres: Int?
            let kcal: Int
            let source: String
        }

        private static let rows: [Row] = [
            Row(id: "w150-1", sport: "running", daysAgo: 0, minutes: 46, metres: 8400, kcal: 590, source: "APPLE_HEALTH"),
            Row(id: "w150-2", sport: "cycling", daysAgo: 1, minutes: 72, metres: 24600, kcal: 710, source: "GARMIN"),
            Row(id: "w150-3", sport: "running", daysAgo: 3, minutes: 38, metres: 7100, kcal: 480, source: "APPLE_HEALTH"),
            Row(id: "w150-4", sport: "strength", daysAgo: 4, minutes: 50, metres: nil, kcal: 320, source: "APPLE_HEALTH"),
            Row(id: "w150-5", sport: "running", daysAgo: 6, minutes: 55, metres: 10200, kcal: 690, source: "GARMIN")
        ]

        private static func list(query: [URLQueryItem]) -> String {
            let sport = query.first { $0.name == "sportType" }?.value
            let offset = Int(query.first { $0.name == "offset" }?.value ?? "0") ?? 0
            let picked = rows.filter { sport == nil || $0.sport == sport }
            let page = offset == 0 ? picked : []
            let json = page.map { row in
                let start = stamp(daysAgo: row.daysAgo, minutesAfterSeven: 0)
                let end = stamp(daysAgo: row.daysAgo, minutesAfterSeven: row.minutes)
                let distance = row.metres.map(String.init) ?? "null"
                return #"{"id":"\#(row.id)","sportType":"\#(row.sport)","startedAt":"\#(start)","endedAt":"\#(end)","#
                    + #""durationSec":\#(row.minutes * 60),"distanceM":\#(distance),"activeEnergyKcal":\#(row.kcal),"#
                    + #""source":"\#(row.source)","externalId":"fixture:\#(row.id)"}"#
            }
            var tail = ""
            if hasKeys, offset == 0 {
                tail = #","sports":[{"sportType":"running","count":3},{"sportType":"cycling","count":1},"#
                    + #"{"sportType":"strength","count":1}],"sources":["APPLE_HEALTH","GARMIN"]"#
            }
            return #"{"workouts":[\#(json.joined(separator: ","))],"#
                + #""meta":{"total":\#(picked.count),"limit":50,"offset":\#(offset),"droppedDuplicates":0}\#(tail)}"#
        }

        // MARK: - Summary

        private static var calendar: String {
            let comparison = { (value: String, change: String) in
                #"{"value":\#(value),"daysWithData":28,"completedDays":28,"completedValue":\#(value),"usual":1,"#
                    + #""usualToDate":1,"referencePeriods":12,"change":\#(change)}"#
            }
            return #"{"period":"month","start":"2026-11-01","end":"2026-11-30","available":"#
                + #"{"steps":true,"activeMinutes":true,"workouts":true,"load":true},"summary":{"#
                + #""steps":\#(comparison("184320", "0.18")),"activeMinutes":\#(comparison("1240", "-0.07")),"#
                + #""workouts":\#(comparison("14", "0.05")),"load":\#(comparison("58.4", "null"))}}"#
        }

        /// The `workouts` list as a PUT left it.
        private final class LayoutStore: @unchecked Sendable {
            private let lock = NSLock()
            private var summary = true
            private var measure = "steps"

            func apply(_ body: [String: Any]) {
                lock.withLock {
                    if let shown = body["summary"] as? Bool { summary = shown }
                    if let next = body["summaryMeasure"] as? String { measure = next }
                }
            }

            var json: String {
                lock.withLock {
                    #"{"view":"list","order":[],"sortDir":"desc","groupBy":"none","groupsOpen":"expanded","#
                        + #""categoryOrder":[],"summary":\#(summary),"summaryMeasure":"\#(measure)","saved":true}"#
                }
            }
        }

        private static let store = LayoutStore()

        private static var layoutJSON: String {
            #"{"version":1,"lists":{"workouts":\#(store.json)}}"#
        }

        // MARK: - Helpers

        private static func stamp(daysAgo: Int, minutesAfterSeven: Int) -> String {
            let calendar = Calendar(identifier: .gregorian)
            let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: .now)) ?? .now
            let date = calendar.date(byAdding: .minute, value: 7 * 60 + minutesAfterSeven, to: day) ?? day
            return ISO8601DateFormatter().string(from: date)
        }

        private static func body(of request: URLRequest) -> [String: Any] {
            var data = request.httpBody
            if data == nil, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = Data()
                var chunk = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let read = stream.read(&chunk, maxLength: chunk.count)
                    guard read > 0 else { break }
                    buffer.append(chunk, count: read)
                }
                data = buffer
            }
            guard let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
            return object
        }

        private static func envelope(_ json: String) -> (status: Int, body: Data) {
            (200, Data(#"{"data":\#(json),"error":null}"#.utf8))
        }
    }
#endif
