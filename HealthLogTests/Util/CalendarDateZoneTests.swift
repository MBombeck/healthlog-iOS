import Foundation
@testable import HealthLog
import ModelsR4
import Testing

/// A date with no time of day reads as the day it states, west of UTC
/// (Los Angeles, UTC-8 in November) and far east of it (Auckland, UTC+13 in
/// November). The server stores such a date at noon UTC, older rows and
/// `@db.Date` columns at UTC midnight (`src/lib/tz/date-only.ts`); web fix
/// 52adc3b30, Discussion MBombeck/HealthLog#1672.
///
/// Every test pins the zone through the `Calendar` it hands the code under
/// test; the device zone is never changed.
@Suite("Calendar dates in every zone")
struct CalendarDateZoneTests {
    static let zones = ["America/Los_Angeles", "Pacific/Auckland"]

    static func calendar(_ identifier: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: identifier) ?? .gmt
        return calendar
    }

    /// The text the same formatter gives for noon of the expected day in the
    /// zone: what a correct reading prints, whatever the locale.
    static func expected(_ year: Int, _ month: Int, _ day: Int, in calendar: Calendar) throws -> String {
        let noon = try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)))
        return HLDateFormat.instantDate(noon, calendar: calendar)
    }

    static func instant(_ raw: String) throws -> Date {
        try #require(ISO8601DateFormatter.fractional.date(from: raw) ?? ISO8601DateFormatter.plain.date(from: raw))
    }

    /// Guard: the zones really move the stored anchors off their day, so a
    /// green test below is not a green by accident.
    @Test("The test zones put both anchors on another day when read as instants")
    func zonesExerciseTheShift() throws {
        let losAngeles = Self.calendar("America/Los_Angeles")
        let auckland = Self.calendar("Pacific/Auckland")
        #expect(try losAngeles.component(.day, from: Self.instant("2026-11-28T00:00:00.000Z")) == 27)
        #expect(try auckland.component(.day, from: Self.instant("2026-11-28T12:00:00.000Z")) == 29)
    }

    // MARK: - The shared helper

    @Test("A key and both anchors read as the stated day", arguments: zones)
    func helperReadsStatedDay(zone: String) throws {
        let calendar = Self.calendar(zone)
        for raw in ["2026-11-28", "2026-11-28T00:00:00.000Z", "2026-11-28T12:00:00.000Z", "2026-11-28T12:00:00Z"] {
            let day = try #require(CalendarDate.localDay(raw, calendar: calendar))
            #expect(calendar.dateComponents([.year, .month, .day], from: day) == DateComponents(year: 2026, month: 11, day: 28))
            #expect(try HLDateFormat.calendarDate(raw, calendar: calendar) == Self.expected(2026, 11, 28, in: calendar))
        }
        #expect(CalendarDate.localDay("2026-02-30", calendar: calendar) == nil)
        #expect(HLDateFormat.calendarDate("soon", calendar: calendar) == "soon")
    }

    @Test("A day picked at local midnight is sent as that day", arguments: zones)
    func pickedDayKeepsItsKey(zone: String) throws {
        let calendar = Self.calendar(zone)
        let midnight = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 28)))
        let lateEvening = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 23, minute: 59)))
        #expect(CalendarDate.key(forPicked: midnight, calendar: calendar) == "2026-11-28")
        #expect(CalendarDate.key(forPicked: lateEvening, calendar: calendar) == "2026-11-28")
        // Read back, the sent key is the picked day again.
        let back = try #require(CalendarDate.localDay("2026-11-28", calendar: calendar))
        #expect(calendar.isDate(back, inSameDayAs: midnight))
    }

    @Test("Only 00:00 and 12:00 UTC are date anchors")
    func anchors() throws {
        #expect(try CalendarDate.isAnchor(Self.instant("2026-11-28T00:00:00.000Z")))
        #expect(try CalendarDate.isAnchor(Self.instant("2026-11-28T12:00:00.000Z")))
        #expect(try !CalendarDate.isAnchor(Self.instant("2026-11-28T12:00:00.001Z")))
        #expect(try !CalendarDate.isAnchor(Self.instant("2026-11-28T08:30:00Z")))
    }

    // MARK: - Documents

    @Test("A document's filing date shows its day on the card and in the link picker", arguments: zones)
    func documentFilingDate(zone: String) throws {
        let calendar = Self.calendar(zone)
        // The server sends the filing date as its key (`dateOnlyKey`).
        #expect(try DocumentFormat.mediumDate("2026-11-28", calendar: calendar) == Self.expected(2026, 11, 28, in: calendar))
        // A dateless document falls back to its upload instant: that is a
        // moment and keeps the device zone's day.
        let uploaded = "2026-11-28T23:30:00.000Z"
        #expect(try DocumentFormat.mediumDate(uploaded, calendar: calendar)
            == HLDateFormat.instantDate(Self.instant(uploaded), calendar: calendar))
    }

    // MARK: - Linked records (documents, doses, medications, labs, visits)

    @Test("A linked record's calendar date shows its day", arguments: zones)
    func relatedCalendarDates(zone: String) throws {
        let calendar = Self.calendar(zone)
        let day = try Self.expected(2026, 11, 28, in: calendar)
        // A dose date at UTC midnight, a medication start (`@db.Date`), a
        // document's filing date at noon UTC and at the older midnight, a
        // date-only lab reading.
        let cases: [(RelatedLink.Kind, String)] = [
            (.vaccination, "2026-11-28T00:00:00.000Z"),
            (.medication, "2026-11-28T00:00:00.000Z"),
            (.document, "2026-11-28T12:00:00.000Z"),
            (.document, "2026-11-28T00:00:00.000Z"),
            (.labResult, "2026-11-28T12:00:00.000Z")
        ]
        for (kind, raw) in cases {
            #expect(RelatedRecordFormat.date(raw, kind: kind, calendar: calendar) == day, "\(kind) \(raw)")
        }
        let link = RelatedLink(kind: .vaccination, recordID: "v1", label: "Influenza", date: "2026-11-28T00:00:00.000Z")
        #expect(RelatedRecordFormat.date(link.date, kind: link.kind, calendar: calendar) == day)
    }

    @Test("A visit and an episode onset stay moments in the device zone", arguments: zones)
    func relatedInstants(zone: String) throws {
        let calendar = Self.calendar(zone)
        for (kind, raw) in [(RelatedLink.Kind.encounter, "2026-11-28T00:00:00.000Z"), (.conditionEpisode, "2026-11-28T12:00:00.000Z")] {
            #expect(try RelatedRecordFormat.date(raw, kind: kind, calendar: calendar)
                == HLDateFormat.instantDate(Self.instant(raw), calendar: calendar))
        }
        // A document without a date of its own carries its upload instant.
        let uploaded = "2026-11-28T23:30:00.000Z"
        #expect(try RelatedRecordFormat.date(uploaded, kind: .document, calendar: calendar)
            == HLDateFormat.instantDate(Self.instant(uploaded), calendar: calendar))
    }

    @Test("A bare day key without a kind stays its day", arguments: zones)
    func relatedDayKey(zone: String) throws {
        let calendar = Self.calendar(zone)
        #expect(try RelatedRecordFormat.date("2026-11-28", calendar: calendar) == Self.expected(2026, 11, 28, in: calendar))
    }

    // MARK: - Conditions

    @Test("An illness day log, felt-better and return day show their day", arguments: zones)
    func illnessDayKeys(zone: String) throws {
        let calendar = Self.calendar(zone)
        #expect(try IllnessDateFormat.mediumDate("2026-11-28", calendar: calendar) == Self.expected(2026, 11, 28, in: calendar))
        // Onset and resolution are moments in the person's zone.
        let onset = "2026-11-28T08:00:00.000Z"
        #expect(try IllnessDateFormat.mediumDate(onset, calendar: calendar)
            == HLDateFormat.instantDate(Self.instant(onset), calendar: calendar))
    }

    @Test("An allergy onset opens on its day and an untouched save writes nothing", arguments: zones)
    func allergyOnsetPicker(zone: String) throws {
        let calendar = Self.calendar(zone)
        for stored in ["2026-11-28T12:00:00.000Z", "2026-11-28T00:00:00.000Z"] {
            let shown = try #require(RecordsDateFormat.pickerDay(forStoredOnset: stored, calendar: calendar))
            #expect(calendar.dateComponents([.year, .month, .day], from: shown) == DateComponents(year: 2026, month: 11, day: 28))
            #expect(RecordsDateFormat.isSameOnsetDay(storedInstant: stored, asPickedDay: shown, calendar: calendar))
        }
    }

    // MARK: - Labs (FHIR export)

    @Test("A date-only lab reading is exported as its date without a time", arguments: zones)
    func fhirLabDateOnly(zone: String) throws {
        let timeZone = try #require(TimeZone(identifier: zone))
        for raw in ["2026-11-28T12:00:00.000Z", "2026-11-28T00:00:00.000Z"] {
            let effective = try #require(DoctorReportToFHIRBundle.labEffective(Self.instant(raw), timeZone: timeZone).value)
            #expect(effective.date.year == 2026)
            #expect(effective.date.month == 11)
            #expect(effective.date.day == 28)
            #expect(effective.time == nil)
        }
        // A drawn reading keeps its instant and time.
        let drawn = try #require(DoctorReportToFHIRBundle.labEffective(Self.instant("2026-11-28T08:30:00Z"), timeZone: timeZone).value)
        #expect(drawn.time != nil)
    }

    // MARK: - Date of birth

    @Test("A date of birth shows its day, stored at midnight, at noon or as an old instant", arguments: zones)
    func dateOfBirthText(zone: String) throws {
        let calendar = Self.calendar(zone)
        let day = try Self.expected(1990, 5, 14, in: calendar)
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        for stored in ["1990-05-14T00:00:00.000Z", "1990-05-14T12:00:00.000Z"] {
            #expect(try AboutMeScreen.dateOfBirthText(Self.instant(stored), accountTimeZone: berlin, calendar: calendar) == day)
        }
        // An older app build sent the picker's instant: 14 May just after
        // midnight in Berlin is 13 May in UTC, read in the account zone.
        let legacy = try Self.instant("1990-05-13T22:30:00.000Z")
        #expect(AboutMeScreen.dateOfBirthText(legacy, accountTimeZone: berlin, calendar: calendar) == day)
    }

    @Test("The age turns on the birthday itself, not a day early or late", arguments: zones)
    func ageOnBirthday(zone: String) throws {
        let calendar = Self.calendar(zone)
        let utc = try #require(TimeZone(identifier: "UTC"))
        let stored = try Self.instant("1990-11-28T00:00:00.000Z")
        let eve = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 22)))
        let morning = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 1)))
        #expect(AboutMeScreen.ageInYears(stored, now: eve, accountTimeZone: utc, calendar: calendar) == 35)
        #expect(AboutMeScreen.ageInYears(stored, now: morning, accountTimeZone: utc, calendar: calendar) == 36)
    }

    @Test("The profile form opens on the stored birthday", arguments: zones)
    func dateOfBirthPicker(zone: String) throws {
        let calendar = Self.calendar(zone)
        let shown = try CalendarDate.birthDay(ofStored: Self.instant("1990-05-14T12:00:00.000Z"), calendar: calendar)
        #expect(calendar.dateComponents([.year, .month, .day], from: shown) == DateComponents(year: 1990, month: 5, day: 14))
        #expect(CalendarDate.key(forPicked: shown, calendar: calendar) == "1990-05-14")
    }

    @Test("A picked date of birth is sent as its day key")
    func dateOfBirthWire() throws {
        let noon = try #require(Calendar.current.date(from: DateComponents(year: 1990, month: 5, day: 14, hour: 12)))
        let data = try JSONEncoder().encode(ProfilePatch(dateOfBirth: .some(noon)))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["dateOfBirth"] as? String == "1990-05-14")
        let cleared = try JSONEncoder().encode(ProfilePatch(dateOfBirth: .some(nil)))
        let clearedJSON = try #require(try JSONSerialization.jsonObject(with: cleared) as? [String: Any])
        #expect(clearedJSON["dateOfBirth"] is NSNull)
    }

    // MARK: - Areas already reading calendar dates (proof, no change)

    @Test("A medication course day reads its day", arguments: zones)
    func medicationCourseDay(zone: String) throws {
        let anchor = try #require(MedicationWireDTO.parseCourseDate("2026-11-28"))
        #expect(MedicationCadenceLogic.courseDay(anchor) == "2026-11-28")
        #expect(MedicationWireDTO.parseCourseDate("2026-11-28T00:00:00.000Z") == anchor)
        // The list prints the anchor in UTC; the shared reader names the
        // same day in the zone.
        let local = CalendarDate.localDay(ofStored: anchor, calendar: Self.calendar(zone))
        #expect(Self.calendar(zone).component(.day, from: local) == 28)
    }

    @Test("A treatment series day and a timeline day read their day", arguments: zones)
    func seriesAndTimelineDays(zone: String) throws {
        let calendar = Self.calendar(zone)
        let series = try #require(TreatmentSeriesDraft.date("2026-11-28", calendar: calendar))
        #expect(TreatmentSeriesDraft.dayKey(series, calendar: calendar) == "2026-11-28")
        let number = try #require(TimelineDay.number("2026-11-28"))
        #expect(calendar.dateComponents([.year, .month, .day], from: TimelineDay.date(number, calendar: calendar))
            == DateComponents(year: 2026, month: 11, day: 28))
    }
}
