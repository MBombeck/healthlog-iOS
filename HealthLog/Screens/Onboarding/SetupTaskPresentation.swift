import Foundation

/// **One row of the setup card, ready to draw.** Pure: the server's task
/// (id, status, value, deadline, count) in, the words and the route out. A
/// task id this build does not know yields no row.
struct SetupTaskPresentation: Equatable, Identifiable, Sendable {
    /// How the value at the row's end reads.
    enum Tone: Equatable, Sendable {
        /// Done or declined: a value, in the foreground.
        case settled
        /// Waiting: quiet.
        case open
        /// A deadline or "Continue": to do, in the foreground.
        case due
        /// A detected problem or a deadline under seven days.
        case warning
    }

    let id: String
    let symbol: String
    let title: String
    /// The one line under the title, where the row needs one.
    let detail: String?
    let value: String
    let tone: Tone
    let route: SetupTaskRoute

    var isSettled: Bool {
        tone == .settled
    }

    /// The rows of the card in the server's order.
    static func rows(
        for tasks: [SetupState.TaskRow],
        resumesNatively: Bool,
        formatDate: (Date) -> String = { HLDateFormat.date($0) }
    ) -> [SetupTaskPresentation] {
        tasks.compactMap { row(for: $0, resumesNatively: resumesNatively, formatDate: formatDate) }
    }

    static func row(
        for task: SetupState.TaskRow,
        resumesNatively: Bool,
        formatDate: (Date) -> String = { HLDateFormat.date($0) }
    ) -> SetupTaskPresentation? {
        guard let route = SetupTaskRoute.resolve(taskID: task.id, resumesNatively: resumesNatively),
              let title = title(for: task.id), let symbol = symbol(for: task.id),
              task.status != .unknown else { return nil }
        return SetupTaskPresentation(
            id: task.id,
            symbol: symbol,
            title: title,
            detail: detail(for: task),
            value: value(for: task, formatDate: formatDate),
            tone: tone(for: task),
            route: route
        )
    }

    /// The day a deadline is shown as: the server's `deadlineDate` as a
    /// calendar day (HealthLog#1643). Only a server that sends the instant
    /// alone has the app read its day, in the profile's time zone.
    static func deadlineDay(
        for task: SetupState.TaskRow,
        profileZone: TimeZone = ProfileDay.timeZone,
        device: Calendar = .current
    ) -> Date? {
        if let day = task.deadlineDate.flatMap({ calendarDay($0, device: device) }) { return day }
        return task.deadline.map { profileDay(of: $0, in: profileZone, device: device) }
    }

    /// Noon on the device's calendar of a `YYYY-MM-DD` day, so a formatter
    /// in the device's zone prints exactly that day. `nil` for anything else.
    static func calendarDay(_ key: String, device: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard key.count == 10, parts.count == 3 else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = device.timeZone
        let day = DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)
        guard day.isValidDate(in: gregorian) else { return nil }
        return gregorian.date(from: day)
    }

    /// Noon on the device's calendar of the day `instant` falls on in
    /// `timeZone`, so a formatter in the device's zone prints that day.
    static func profileDay(of instant: Date, in timeZone: TimeZone, device: Calendar = .current) -> Date {
        var profile = Calendar(identifier: .gregorian)
        profile.timeZone = timeZone
        var day = profile.dateComponents([.year, .month, .day], from: instant)
        day.hour = 12
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = device.timeZone
        return gregorian.date(from: day) ?? instant
    }

    static func tone(for task: SetupState.TaskRow) -> Tone {
        if task.status == .warning { return .warning }
        if task.isSettled { return .settled }
        return task.hasDeadline || task.id == "resume" ? .due : .open
    }

    /// The value at the row's end, in the web's order of precedence: a
    /// count, a deadline on an open row, the server's value word, "Continue"
    /// on the resume row, else done or not set up.
    static func value(for task: SetupState.TaskRow, formatDate: (Date) -> String) -> String {
        if let count = task.count {
            return String(localized: "setup.value.count \(count.done) \(count.total)")
        }
        if !task.isSettled, let day = deadlineDay(for: task) {
            return String(localized: "setup.value.until \(formatDate(day))")
        }
        if let word = task.value.flatMap({ valueWord($0, taskID: task.id) }) { return word }
        if task.id == "resume" { return String(localized: "setup.value.continue") }
        return task.isSettled ? String(localized: "setup.value.done") : String(localized: "setup.value.notSetUp")
    }

    /// The value words a person's rows carry (HealthLog#1643): the second
    /// factor says how, the Coach says on, off or that a key is missing;
    /// every other row carries none. Anything else is no value, and the row
    /// reads as done or not set up.
    static func valueWord(_ value: String, taskID: String) -> String? {
        switch (taskID, value) {
        case ("second-factor", "passkey"): String(localized: "setup.value.passkey")
        case ("second-factor", "authenticator"): String(localized: "setup.value.authenticator")
        case ("coach", "on"): String(localized: "setup.value.on")
        case ("coach", "off"): String(localized: "setup.value.off")
        case ("coach", "add-key"): String(localized: "setup.value.addKey")
        default: nil
        }
    }

    static func title(for taskID: String) -> String? {
        switch taskID {
        case "resume": String(localized: "setup.task.resume")
        case "medication": String(localized: "setup.task.medication")
        case "second-factor": String(localized: "setup.task.secondFactor")
        case "about-you": String(localized: "setup.task.aboutYou")
        case "reading": String(localized: "setup.task.reading")
        case "source": String(localized: "setup.task.source")
        case "second-channel": String(localized: "setup.task.secondChannel")
        case "coach": String(localized: "setup.task.coach")
        case "managed-profile": String(localized: "setup.task.managedProfile")
        default: nil
        }
    }

    static func detail(for task: SetupState.TaskRow) -> String? {
        switch task.id {
        case "second-factor" where task.hasDeadline: String(localized: "setup.task.requiredHere")
        case "about-you": String(localized: "setup.task.aboutYou.detail")
        case "second-channel": String(localized: "setup.task.secondChannel.detail")
        default: nil
        }
    }

    static func symbol(for taskID: String) -> String? {
        switch taskID {
        case "resume": "play"
        case "medication": "pills"
        case "second-factor": "touchid"
        case "about-you": "person"
        case "reading": "waveform.path.ecg"
        case "source": "powerplug"
        case "second-channel": "bubble.left"
        case "coach": "sparkles"
        case "managed-profile": "person.badge.plus"
        default: nil
        }
    }
}
