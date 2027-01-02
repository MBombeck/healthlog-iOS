import Foundation

/// The symbol of the imaging destination (the web's `ScanLine`).
enum ImagingSymbols {
    static let module = "viewfinder"
}

/// The words of the imaging page, from the exam alone. Pure, so the row and
/// the date are pinned by tests in any zone.
enum ImagingPresentation {
    /// The exam day in the user's date style, on the day it states in every
    /// zone (UTC midnight is the evening before west of UTC).
    static func day(_ exam: ImagingExam, calendar: Calendar = .current, defaults: UserDefaults = .standard) -> String {
        HLDateFormat.calendarDate(exam.performedAt, calendar: calendar, defaults: defaults)
    }

    /// A document's linked exam day, read the same way as the exam's own.
    static func day(_ link: DocumentImagingLink, calendar: Calendar = .current, defaults: UserDefaults = .standard) -> String {
        HLDateFormat.calendarDate(link.performedAt, calendar: calendar, defaults: defaults)
    }

    /// The row's one meta line: the day and the clinic.
    static func detail(_ exam: ImagingExam, calendar: Calendar = .current, defaults: UserDefaults = .standard) -> String? {
        HLRowDetail.joined([day(exam, calendar: calendar, defaults: defaults), exam.facility])
    }

    /// The files a reader may see: a file the grant does not reach is left
    /// out, as on the web.
    static func visibleDocuments(_ exam: ImagingExam) -> [ImagingExamDocument] {
        exam.documents.filter(\.isVisible)
    }

    /// "2 files", for the row's value and VoiceOver; `nil` without files.
    static func fileCount(_ exam: ImagingExam) -> String? {
        let count = visibleDocuments(exam).count
        guard count > 0 else { return nil }
        return String(localized: "imaging.fileCount \(count)")
    }

    /// A linked document's filing date, a calendar day.
    static func documentDate(_ document: ImagingExamDocument, calendar: Calendar = .current) -> String? {
        document.date.map { HLDateFormat.calendarDate($0, calendar: calendar) }
    }

    /// The exams by the year of their day, in the order given (the store's,
    /// newest first), so a long history reads in steps like the mood
    /// history's months (#1672). An exam whose day cannot be read goes into
    /// a group of its own at the end, named ``ImagingYearGroup/undated``.
    static func yearGroups(_ exams: [ImagingExam]) -> [ImagingYearGroup] {
        var groups: [ImagingYearGroup] = []
        var undated: [ImagingExam] = []
        for exam in exams {
            guard let year = exam.dayKey.map({ String($0.prefix(4)) }) else {
                undated.append(exam)
                continue
            }
            if let last = groups.indices.last, groups[last].year == year {
                groups[last].exams.append(exam)
            } else if let index = groups.firstIndex(where: { $0.year == year }) {
                groups[index].exams.append(exam)
            } else {
                groups.append(ImagingYearGroup(year: year, exams: [exam]))
            }
        }
        if !undated.isEmpty { groups.append(ImagingYearGroup(year: ImagingYearGroup.undated, exams: undated)) }
        return groups
    }

    /// The day the date picker shows for a new exam: today.
    static func todayKey(calendar: Calendar = .current, now: Date = .now) -> String {
        CalendarDate.key(forPicked: now, calendar: calendar)
    }

    /// The earliest day the server takes (from 1900).
    static func pickerRange(calendar: Calendar = .current, now: Date = .now) -> ClosedRange<Date> {
        let earliest = calendar.date(from: DateComponents(year: 1900, month: 1, day: 1, hour: 12)) ?? .distantPast
        return earliest ... now
    }
}

/// One year of exams in the list.
struct ImagingYearGroup: Identifiable, Equatable {
    /// The id of the group of exams whose day cannot be read.
    static let undated = ""

    let year: String
    var exams: [ImagingExam]

    var id: String {
        year
    }

    /// The heading: the year itself, the plain "Exams" for the undated group.
    var title: String {
        year == Self.undated ? String(localized: "imaging.examsHeading") : year
    }
}
