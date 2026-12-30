import Foundation
@testable import HealthLog
import Testing

/// **One zone for everything picked and shown** (HealthLog #2279). A raw
/// `DatePicker` and a bare `.current` read the phone's zone; a dose picked in
/// one and listed in the other stood hours beside its slot.
@Suite("Guard: dates are picked and shown in the person's zone")
struct PersonZoneGuardTests {
    private static let berlin = TimeZone(identifier: "Europe/Berlin") ?? .gmt
    private static let newYork = TimeZone(identifier: "America/New_York") ?? .gmt

    /// What reads the phone's zone on purpose.
    private static let aboutTheDevice: Set = [
        "HealthLog/Screens/Onboarding/SetupUnitsStep.swift", // the zone a new account starts in
        "HealthLog/Screens/Settings/Sub/SyncDiagnosticsReport.swift", // Apple Health's own days
        "HealthLog/DesignSystem/HLDatePicker.swift" // whether to name the zone
    ]

    /// Pickers that show a day and keep an instant, because the list, the link
    /// or the server's field behind them is one. A plain day is a
    /// ``CalendarDay``: as noon in a zone it moves when the zone changes under
    /// an open form.
    private static let dayOfAnInstant: Set = [
        "HealthLog/Screens/GLP1/PenInventoryView.swift", // purchasedAt
        "HealthLog/Screens/GLP1/TitrationLadderSection.swift", // effectiveFrom
        "HealthLog/Screens/Measurements/MeasurementListFilters.swift", // the list's bounds
        "HealthLog/Screens/Medications/MedicationSupplyEditorSheet.swift", // printedExpiry
        "HealthLog/Screens/Notifications/MeasurementReminderCreateSheet+Sections.swift", // anchorDate
        "HealthLog/Screens/Sharing/UnifiedSharingScreen.swift" // expiresAt
    ]

    private static func offenders(in sources: [String: String]) -> [String] {
        let pickers = /\b(Multi)?DatePicker\(/.wordBoundaryKind(.simple)
        let zones = /\bCalendar\.(current|autoupdatingCurrent)\b|\bTimeZone\.(current|autoupdatingCurrent)\b|: Calendar = \.current\b|: TimeZone = \.current\b|\b(timeZone|calendar): \.current\b/
            .wordBoundaryKind(.simple)
        let words = /\.formatted\((date:|\.dateTime)/
        // A picker's kind. `.day(key:)` is a cell of the cycle calendar.
        let days = /kind: \.day\b(?!\()/.wordBoundaryKind(.simple)
        var found: [String] = []
        for (path, source) in sources {
            let wraps = path.hasSuffix("HLDatePicker.swift") || path.hasSuffix("HLAdaptiveDatePickerStyle.swift")
            if !wraps, source.contains(pickers) { found.append("\(path): use HLDatePicker") }
            if !aboutTheDevice.contains(path), source.contains(zones) { found.append("\(path): use .person") }
            if !wraps, !dayOfAnInstant.contains(path), source.contains(days) {
                found.append("\(path): a day is a CalendarDay, HLDatePicker(day:)")
            }
            if source.contains(words) { found.append("\(path): use HLDateFormat or HLTimeFormat") }
        }
        return found.sorted()
    }

    @Test("no screen picks or words a date in the phone's zone")
    func screens() throws {
        let root = Phase8SourceScan.repositoryRoot
        var sources: [String: String] = [:]
        for folder in [
            "HealthLog/Screens",
            "HealthLog/DesignSystem",
            "HealthLog/Components",
            "HealthLog/WidgetShared",
            "HealthLogWidgets",
            "HealthLogWatch", "HealthLogWatchWidgets", "HealthLog/WatchConnectivity"
        ] {
            let walk = try #require(FileManager.default.enumerator(
                at: root.appendingPathComponent(folder),
                includingPropertiesForKeys: nil
            ))
            for case let url as URL in walk where url.pathExtension == "swift" {
                let path = String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
                // Fires notifications by the phone's clock.
                guard path != "HealthLog/WidgetShared/ResolvedDoseLedger.swift",
                      path != "HealthLog/WidgetShared/MedicationReminderClock.swift" else { continue }
                sources[path] = try Phase8SourceScan.stripped(path)
            }
        }
        #expect(sources.count > 400, "the scan must see the app")
        let found = Self.offenders(in: sources)
        #expect(found.isEmpty, "\(found)")
    }

    @Test("the guard sees each kind", arguments: [
        "DatePicker(selection: $date) {}", "let calendar = Calendar.current", "TimeZone.current.identifier",
        "func day(calendar: Calendar = .current)",
        "date.formatted(date: .abbreviated, time: .shortened)", "make(timeZone: .current)",
        "HLDatePicker(selection: $birthday, kind: .day) {}"
    ])
    func seesEach(source: String) {
        #expect(Self.offenders(in: ["New.swift": source]).count == 1)
        #expect(Self.offenders(in: ["New.swift": "HLDatePicker(day: $day) {}"]).isEmpty)
        #expect(Self.offenders(in: ["New.swift": "GridCell(id: key, kind: .day(key: key, dto: nil))"]).isEmpty)
    }

    /// A picker that asks for the zone on every redraw lets the time shown jump
    /// when the profile's zone changes under an open form.
    @Test("the picker holds the zone it opened with")
    func pickerHoldsItsZone() throws {
        let source = try Phase8SourceScan.stripped("HealthLog/DesignSystem/HLDatePicker.swift")
        #expect(source.contains("@State private var zone: TimeZone"))
        #expect(source.contains("_zone = State(initialValue: kind.zone)"))
    }

    // MARK: - What is shown

    /// 08:00 in Berlin.
    private static let dose = ISO8601DateFormatter().date(from: "2026-12-25T07:00:00Z") ?? .distantPast

    @Test("a dose reads the same in the list, in words and in the plan, whatever the phone's zone")
    func shownInTheProfileZone() throws {
        let defaults = try #require(UserDefaults(suiteName: "tests.person-zone"))
        defaults.set(HLTimeFormat.twentyFourHour.rawValue, forKey: HLTimeFormat.defaultsKey)
        PersonZone.$pinned.withValue(Self.berlin) {
            #expect(HLTimeFormat.time(Self.dose, defaults: defaults) == "08:00")
            #expect(HLDateFormat.dateTime(Self.dose, defaults: defaults).contains("8:00"))
        }
        PersonZone.$pinned.withValue(Self.newYork) {
            #expect(HLTimeFormat.time(Self.dose, defaults: defaults) == "02:00")
            #expect(HLDateFormat.dateTime(Self.dose, defaults: defaults).contains("2:00"))
            // Christmas Eve 23:30 there, already the 25th in Berlin.
            let evening = Self.dose.addingTimeInterval(-2.5 * 3600)
            let day = HLDateFormat.dayMonth(evening, locale: Locale(identifier: "de_DE"))
            #expect(day.hasPrefix("24."))
        }
    }

    @Test("the zone is named only where the phone's clock says something else")
    func zoneNote() throws {
        func words(_ person: TimeZone, _ device: TimeZone, at date: Date? = nil) -> String? {
            ReadingTimeZone.note(at: date, now: Self.dose, person: person, device: device) { _ in "12:05" }
        }
        #expect(words(Self.newYork, Self.berlin) == "New York, 12:05")
        #expect(words(Self.berlin, Self.berlin) == nil)
        #expect(try words(Self.berlin, #require(TimeZone(identifier: "Europe/Amsterdam"))) == nil, "the same clock")
        // Phoenix and Denver differ only in summer: named for a summer entry.
        let phoenix = try #require(TimeZone(identifier: "America/Phoenix"))
        let denver = try #require(TimeZone(identifier: "America/Denver"))
        #expect(words(phoenix, denver) == nil)
        #expect(words(phoenix, denver, at: Self.dose.addingTimeInterval(-170 * 86400)) == "Phoenix, 12:05")
    }
}
