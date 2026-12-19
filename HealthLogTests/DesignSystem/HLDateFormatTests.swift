import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// Locks the date-format primitive that mirrors the server's
/// `User.dateFormat` (`AUTO | DMY | MDY | YMD`). Verifies each preference renders
/// the numeric field order its server counterpart pins (DMY → dd.MM.yyyy,
/// MDY → MM/dd/yyyy, YMD → yyyy-MM-dd) and that the raw values round-trip the
/// server enum.
@Suite("HLDateFormat")
struct HLDateFormatTests {
    /// A fixed instant: 2026-06-17 (June = month 06, day 17, year 2026) at
    /// midday UTC so no timezone shift crosses a day boundary in the test host.
    private var sample: Date {
        var c = DateComponents()
        c.year = 2026
        c.month = 6
        c.day = 17
        c.hour = 12
        c.timeZone = TimeZone(identifier: "UTC")
        return Calendar(identifier: .gregorian).date(from: c)!
    }

    @Test("raw values mirror the server enum")
    func rawValuesMatchServer() {
        #expect(HLDateFormat.auto.rawValue == "AUTO")
        #expect(HLDateFormat.dayMonthYear.rawValue == "DMY")
        #expect(HLDateFormat.monthDayYear.rawValue == "MDY")
        #expect(HLDateFormat.yearMonthDay.rawValue == "YMD")
        #expect(HLDateFormat.allCases.count == 4)
    }

    @Test("DMY renders day-month-year (de-DE order)")
    func dmyOrder() throws {
        let s = HLDateFormat.dayMonthYear.formatDate(sample, style: .numeric)
        // de-DE numeric date: 17.06.2026 — day leads, dotted separators.
        #expect(s.contains("17"))
        #expect(s.contains("2026"))
        let dayIdx = try #require(s.range(of: "17")?.lowerBound)
        let yearIdx = try #require(s.range(of: "2026")?.lowerBound)
        #expect(dayIdx < yearIdx, "day must precede year in DMY (\(s))")
    }

    @Test("MDY renders month-day-year (en-US order)")
    func mdyOrder() throws {
        let s = HLDateFormat.monthDayYear.formatDate(sample, style: .numeric)
        // en-US numeric date: 6/17/2026 — month leads.
        #expect(s.contains("17"))
        #expect(s.contains("2026"))
        // Month (6) appears before the day (17) before the year.
        let dayIdx = try #require(s.range(of: "17")?.lowerBound)
        let yearIdx = try #require(s.range(of: "2026")?.lowerBound)
        #expect(dayIdx < yearIdx, "day must precede year in MDY (\(s))")
        // Slash separators are the en-US numeric convention.
        #expect(s.contains("/"), "en-US numeric date uses slashes (\(s))")
    }

    @Test("YMD renders ISO year-month-day order")
    func ymdOrder() throws {
        let s = HLDateFormat.yearMonthDay.formatDate(sample, style: .numeric)
        // en-CA numeric date: 2026-06-17 — year leads.
        #expect(s.contains("2026"))
        #expect(s.contains("17"))
        let yearIdx = try #require(s.range(of: "2026")?.lowerBound)
        let dayIdx = try #require(s.range(of: "17")?.lowerBound)
        #expect(yearIdx < dayIdx, "year must precede day in YMD (\(s))")
    }

    @Test("abbreviated style includes a month name and the year")
    func abbreviatedStyle() {
        let s = HLDateFormat.dayMonthYear.formatDate(sample, style: .abbreviated)
        #expect(s.contains("2026"))
        #expect(s.contains("17"))
    }

    private static let pinnedOrders: [HLDateFormat] = [.dayMonthYear, .monthDayYear, .yearMonthDay]
    private static let styles: [(HLDateFormat.Style, Date.FormatStyle.DateStyle)] = [
        (.numeric, .numeric), (.abbreviated, .abbreviated), (.long, .long), (.complete, .complete)
    ]

    @Test("Korean numeric dates keep the pinned field order", arguments: Self.pinnedOrders)
    func koreanNumericOrder(_ order: HLDateFormat) throws {
        let suite = "HLDateFormatTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        AppLanguage.$pinned.withValue(.ko) {
            #expect(AppLanguage.ko.dayMonthYearLocale.identifier == "en_GB")
            let expected: [Int] = switch order {
            case .auto: []
            case .dayMonthYear: [17, 6, 2026]
            case .monthDayYear: [6, 17, 2026]
            case .yearMonthDay: [2026, 6, 17]
            }
            for text in [
                order.formatDate(sample, style: .numeric),
                order.formatDateTime(sample, style: .numeric, defaults: defaults)
            ] {
                let fields = text.split { !$0.isNumber }.prefix(3).compactMap { Int($0) }
                #expect(fields == expected, "\(order) must keep numeric field order (\(text))")
            }
        }
    }

    @Test("Korean spelled-out dates and date-times stay Korean for every pinned order", arguments: Self.pinnedOrders)
    func koreanSpelledOutStyles(_ order: HLDateFormat) throws {
        let suite = "HLDateFormatTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        AppLanguage.$pinned.withValue(.ko) {
            for (style, _) in Self.styles.dropFirst() {
                for text in [
                    order.formatDate(sample, style: style),
                    order.formatDateTime(sample, style: style, defaults: defaults)
                ] {
                    #expect(text.contains("2026년"), "\(order)/\(style) must use the Korean year (\(text))")
                    #expect(text.contains("6월"), "\(order)/\(style) must use the Korean month (\(text))")
                    #expect(text.contains("17일"), "\(order)/\(style) must include the day (\(text))")
                }
            }
        }
    }

    @Test("AUTO keeps the device locale under a Korean interface")
    func koreanAutoKeepsDeviceLocale() throws {
        let suite = "HLDateFormatTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        AppLanguage.$pinned.withValue(.ko) {
            #expect(HLDateFormat.auto.formattingLocale == Locale.current)
            for (style, dateStyle) in Self.styles {
                let date = sample.formatted(Date.FormatStyle(date: dateStyle, time: .omitted).locale(.current))
                let dateTime = sample.formatted(Date.FormatStyle(date: dateStyle, time: .shortened).locale(.current))
                #expect(HLDateFormat.auto.formatDate(sample, style: style) == date)
                #expect(HLDateFormat.auto.formatDateTime(sample, style: style, defaults: defaults) == dateTime)
            }
        }
    }

    @Test(
        "German, English, Dutch, Spanish and Russian keep their pinned locales for all styles",
        arguments: [AppLanguage.de, .en, .nl, .es, .ru]
    )
    func existingLanguagesKeepPinnedLocales(_ language: AppLanguage) throws {
        let suite = "HLDateFormatTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dayFirst = switch language {
        case .de: Locale(identifier: "de_DE")
        case .en: Locale(identifier: "en_GB")
        case .nl: Locale(identifier: "nl_NL")
        case .ko: Locale(identifier: "en_GB")
        case .es: Locale(identifier: "es_ES")
        case .ru: Locale(identifier: "ru_RU")
        // Chinese is year first like Korean, so its DMY locale is the numeric
        // stand-in `en_GB` too (see AppLanguage.dayMonthYearLocale).
        case .zhHans: Locale(identifier: "en_GB")
        }
        AppLanguage.$pinned.withValue(language) {
            let locales = [dayFirst, Locale(identifier: "en_US"), Locale(identifier: "en_CA")]
            for (order, locale) in zip(Self.pinnedOrders, locales) {
                #expect(order.formattingLocale == locale)
                for (style, dateStyle) in Self.styles {
                    let date = sample.formatted(Date.FormatStyle(date: dateStyle, time: .omitted).locale(locale))
                    let dateTime = sample.formatted(Date.FormatStyle(date: dateStyle, time: .shortened).locale(locale))
                    #expect(order.formatDate(sample, style: style) == date, "\(language)/\(order)/\(style)")
                    #expect(order.formatDateTime(sample, style: style, defaults: defaults) == dateTime)
                }
            }
        }
    }

    @Test("static convenience reads the UserDefaults mirror")
    func staticConvenienceReadsMirror() throws {
        let suite = "HLDateFormatTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(HLDateFormat.yearMonthDay.rawValue, forKey: HLDateFormat.defaultsKey)
        #expect(HLDateFormat.current(defaults: defaults) == .yearMonthDay)

        let s = HLDateFormat.date(sample, style: .numeric, defaults: defaults)
        let yearIdx = try #require(s.range(of: "2026")?.lowerBound)
        let dayIdx = try #require(s.range(of: "17")?.lowerBound)
        #expect(yearIdx < dayIdx)
    }

    @Test("unset mirror defaults to AUTO")
    func unsetDefaultsToAuto() throws {
        let suite = "HLDateFormatTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(HLDateFormat.current(defaults: defaults) == .auto)
    }
}

/// Locks the compact **day + month** helper that appends the year ONLY
/// when the date isn't in `now`'s calendar year, so historical rows (the
/// workouts overview, the measurement feed) are never ambiguous about which
/// year they belong to. `now`, `locale` and `calendar` are all injected so the
/// suite is deterministic across time zones and host locales.
@Suite("HLDateFormat.dayMonth (year-when-not-current)")
struct HLDateFormatDayMonthTests {
    /// A fixed Gregorian/UTC calendar so the year comparison is stable
    /// regardless of the test host's time zone.
    private var utcCalendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    /// Build a fixed instant at midday UTC so no timezone shift crosses a day
    /// (or year) boundary in the test host.
    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var c = DateComponents()
        c.year = year
        c.month = month
        c.day = day
        c.hour = 12
        c.timeZone = TimeZone(identifier: "UTC")
        return Calendar(identifier: .gregorian).date(from: c)!
    }

    private let de = Locale(identifier: "de_DE")
    private let en = Locale(identifier: "en_US")

    @Test("same year → no year appended (de)")
    func sameYearDE() {
        let s = HLDateFormat.dayMonth(
            date(2026, 6, 14), relativeTo: date(2026, 9, 1), locale: de, calendar: utcCalendar
        )
        #expect(s.contains("14"))
        #expect(!s.contains("2026"), "same-year form must stay compact (\(s))")
    }

    @Test("same year → no year appended (en)")
    func sameYearEN() {
        let s = HLDateFormat.dayMonth(
            date(2026, 3, 2), relativeTo: date(2026, 9, 1), locale: en, calendar: utcCalendar
        )
        #expect(!s.contains("2026"), "same-year form must stay compact (\(s))")
    }

    @Test("prior year → year shown (de)")
    func priorYearDE() {
        let s = HLDateFormat.dayMonth(
            date(2024, 6, 14), relativeTo: date(2026, 9, 1), locale: de, calendar: utcCalendar
        )
        #expect(s.contains("14"))
        #expect(s.contains("2024"), "prior-year date must surface the year (\(s))")
    }

    @Test("prior year → year shown (en)")
    func priorYearEN() {
        let s = HLDateFormat.dayMonth(
            date(2024, 6, 14), relativeTo: date(2026, 9, 1), locale: en, calendar: utcCalendar
        )
        #expect(s.contains("2024"), "prior-year date must surface the year (\(s))")
    }

    @Test("year boundary: Dec 31 last year vs Jan 1 this year")
    func yearBoundary() {
        let now = date(2026, 1, 1)
        // Dec 31 of the previous year is NOT the current year → year shown.
        let lastYear = HLDateFormat.dayMonth(
            date(2025, 12, 31), relativeTo: now, locale: en, calendar: utcCalendar
        )
        #expect(lastYear.contains("2025"), "Dec 31 last year must show the year (\(lastYear))")
        // Jan 1 of the current year → compact form, no year.
        let thisYear = HLDateFormat.dayMonth(
            date(2026, 1, 1), relativeTo: now, locale: en, calendar: utcCalendar
        )
        #expect(!thisYear.contains("2026"), "same-year Jan 1 must stay compact (\(thisYear))")
    }

    @Test("de and en render locale-specific forms for the same date")
    func localeForms() {
        let now = date(2026, 9, 1)
        let d = date(2024, 3, 5)
        let deStr = HLDateFormat.dayMonth(d, relativeTo: now, locale: de, calendar: utcCalendar)
        let enStr = HLDateFormat.dayMonth(d, relativeTo: now, locale: en, calendar: utcCalendar)
        #expect(deStr.contains("2024") && enStr.contains("2024"))
        #expect(deStr != enStr, "de and en day+month forms must differ (\(deStr) vs \(enStr))")
    }

    @Test("appendingYearIfNeeded threads the year onto a weekday+time base")
    func appendingYearWeekdayBase() {
        let now = date(2026, 9, 1)
        let base = Date.FormatStyle()
            .weekday(.abbreviated).day().month().hour().minute()
            .locale(en)
        let historical = HLDateFormat.appendingYearIfNeeded(
            date(2023, 6, 14), base: base, relativeTo: now, calendar: utcCalendar
        )
        #expect(historical.contains("2023"), "historical row must show the year (\(historical))")
        let current = HLDateFormat.appendingYearIfNeeded(
            date(2026, 6, 14), base: base, relativeTo: now, calendar: utcCalendar
        )
        #expect(!current.contains("2026"), "current-year row must stay compact (\(current))")
    }
}
