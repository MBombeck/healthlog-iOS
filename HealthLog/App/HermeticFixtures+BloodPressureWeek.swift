import Foundation

/// **A server with the blood pressure week** (#308). Under
/// `-uitest-bp-week` the fixture server lists `measurements.bp-home-week` and
/// holds no week; `-uitest-bp-week-new`, `-running`, `-finished` and `-few`
/// answer with a week on its first morning, one on its fourth day waiting for
/// a second reading, a finished one, and a finished one below the floor.
/// Dates are relative to today, values are invented.
enum BloodPressureWeekFixtures {
    static let argument = "-uitest-bp-week"

    enum State: String, CaseIterable {
        case new, running, finished, few

        var argument: String {
            "\(BloodPressureWeekFixtures.argument)-\(rawValue)"
        }
    }

    static func response(forPath path: String, method: String) -> (status: Int, body: Data)? {
        let state = State.allCases.first { FixtureSwitches.arguments.contains($0.argument) }
        guard state != nil || FixtureSwitches.arguments.contains(argument) else { return nil }
        switch (method, path) {
        case ("GET", "/api/version"):
            return (200, Data(#"{"data":{"version":"1.51.0","features":["measurements.bp-home-week"]},"error":null}"#.utf8))
        case ("GET", BloodPressureWeekRepository.path):
            return (200, envelope(state.map { json($0) }))
        case ("POST", BloodPressureWeekRepository.path):
            return (201, envelope(json(.new)))
        case ("POST", _) where path.hasPrefix(BloodPressureWeekRepository.path):
            return (200, envelope(nil))
        default:
            return nil
        }
    }

    /// The decoded week of a state, for previews.
    static func week(_ state: State) -> BloodPressureWeek? {
        try? JSONDecoder.hlDefault.decode(BloodPressureWeek.self, from: Data(json(state).utf8))
    }

    private static func envelope(_ week: String?) -> Data {
        Data(#"{"data":{"week":\#(week ?? "null")},"error":null}"#.utf8)
    }

    // MARK: - JSON

    static func json(_ state: State, now: Date = .now) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let offset = switch state {
        case .new: 0
        case .running: -3
        case .finished, .few: -8
        }
        let first = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) ?? now
        let days = (0 ..< 7).map { index in
            day(index, of: state, start: calendar.date(byAdding: .day, value: index, to: first) ?? first, calendar: calendar)
        }
        let running = state == .new || state == .running
        let step = state == .running
            ? #"{"kind":"second_reading","slot":"morning","after":"\#(iso(now))","until":"\#(iso(now.addingTimeInterval(540)))"}"#
            : "null"
        return #"{"id":"bpw_fixture","status":"\#(running ? "active" : "completed")","plannedDays":7,"#
            + #""dayIndexToday":\#(running ? String(1 - offset) : "null"),"timeZone":"\#(calendar.timeZone.identifier)","#
            + #""days":[\#(days.joined(separator: ","))],"progress":\#(progress(state)),"summary":\#(summary(state)),"nextStep":\#(step)}"#
    }

    private static func slotStates(_ state: State, day: Int) -> (morning: String, evening: String) {
        switch state {
        case .new:
            return (day == 0 ? "open" : "upcoming", "upcoming")
        case .running:
            let morning = ["complete", "complete", "missed", "one"]
            return (day < 4 ? morning[day] : "upcoming", day < 3 ? "complete" : "upcoming")
        case .finished:
            return ("complete", day == 5 ? "one" : "complete")
        case .few:
            return (day < 2 ? "complete" : "missed", day == 1 ? "complete" : "missed")
        }
    }

    private static func day(_ index: Int, of state: State, start: Date, calendar: Calendar) -> String {
        let states = slotStates(state, day: index)
        let key = CalendarDate.key(forPicked: start, calendar: calendar)
        func slot(_ name: String, hour: Int, systolic: Int, diastolic: Int) -> String {
            let count = name == "complete" ? 2 : name == "one" ? 1 : 0
            let readings = (0 ..< count).map { number in
                let at = calendar.date(bySettingHour: hour, minute: 10 + number, second: 0, of: start) ?? start
                return #"{"measurementId":"bp_\#(index)_\#(hour)_\#(number)","at":"\#(iso(at))","systolic":\#(systolic + index - number * 2),"#
                    + #""diastolic":\#(diastolic + index % 3 - number),"pulse":68,"source":"MANUAL","#
                    + #""counted":\#(index > 0),"reason":\#(index > 0 ? "null" : #""day_one""#)}"#
            }
            return #"{"state":"\#(name)","readings":[\#(readings.joined(separator: ","))]}"#
        }
        return #"{"day":"\#(key)","dayIndex":\#(index + 1),"counted":\#(index > 0),"#
            + #""morning":\#(slot(states.morning, hour: 7, systolic: 129, diastolic: 83)),"#
            + #""evening":\#(slot(states.evening, hour: 19, systolic: 123, diastolic: 79))}"#
    }

    private static func progress(_ state: State) -> String {
        let counted = switch state {
        case .new: 0
        case .running: 7
        case .finished: 23
        case .few: 4
        }
        return #"{"countedReadings":\#(counted),"plannedReadings":24,"completeSlots":\#(counted / 2),"plannedSlots":12}"#
    }

    private static func summary(_ state: State) -> String {
        func mean(_ systolic: Int, _ diastolic: Int, _ count: Int) -> String {
            state == .finished
                ? #"{"systolic":\#(systolic),"diastolic":\#(diastolic),"readingCount":\#(count)}"#
                : #"{"systolic":null,"diastolic":null,"readingCount":0}"#
        }
        return #"{"overall":\#(mean(128, 82, 23)),"morning":\#(mean(131, 84, 12)),"evening":\#(mean(125, 80, 11)),"#
            + #""pulse":\#(state == .finished ? "68" : "null"),"minReadings":12,"manualCount":3,"deviceCount":20,"#
            + #""reference":{"systolic":135,"diastolic":85,"citationId":"\#(MedicalSourceID.esh2021HomeBloodPressure.rawValue)"}}"#
    }

    private static func iso(_ date: Date) -> String {
        ISO8601DateFormatter.fractional.string(from: date)
    }
}
