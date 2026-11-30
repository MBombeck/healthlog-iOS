import Foundation

/// What the exam sheet edits: one draft for adding and editing. Modality and
/// day are required, as on the server; everything else may stay empty and be
/// filled in later.
struct ImagingExamDraft: Equatable {
    var modality: ImagingModality?
    /// Noon of the picked day in the device zone (``CalendarDate``).
    var day: Date
    var side: ImagingSide?
    var bodyPart = ""
    var facility = ""
    var requestingDoctor = ""
    var conclusion = ""
    /// The filed documents in order, the hidden ones of a grant without the
    /// vault included, so an edit never unlinks what it cannot show.
    var documentIds: [String] = []

    init(exam: ImagingExam?, calendar: Calendar = .current, now: Date = .now) {
        modality = exam?.modality
        day = exam?.localDay(calendar: calendar) ?? CalendarDate.localDay(
            ImagingPresentation.todayKey(calendar: calendar, now: now), calendar: calendar
        ) ?? now
        side = exam?.side
        bodyPart = exam?.bodyPart ?? ""
        facility = exam?.facility ?? ""
        requestingDoctor = exam?.requestingDoctor ?? ""
        conclusion = exam?.conclusion ?? ""
        documentIds = exam?.documents.map(\.id) ?? []
    }

    /// The day as the server keys it.
    func dayKey(calendar: Calendar = .current) -> String {
        CalendarDate.key(forPicked: day, calendar: calendar)
    }

    var canSave: Bool {
        modality != nil
    }

    /// Adds a stored document once.
    mutating func link(_ id: String) {
        guard !documentIds.contains(id), documentIds.count < ImagingTextLimit.documents else { return }
        documentIds.append(id)
    }

    mutating func unlink(_ id: String) {
        documentIds.removeAll { $0 == id }
    }

    /// `dateOnly`: the server lists `records.date-only-input` and takes the
    /// day key as `performedAt` (``ImagingExamWire/performedAt(forDay:dateOnly:)``).
    func createBody(calendar: Calendar = .current, dateOnly: Bool = DateOnlyInput.isOpen()) -> ImagingExamCreate? {
        guard let modality else { return nil }
        return ImagingExamCreate(
            modality: modality,
            day: dayKey(calendar: calendar),
            side: side,
            bodyPart: bodyPart,
            facility: facility,
            requestingDoctor: requestingDoctor,
            conclusion: conclusion,
            documentIds: documentIds,
            dateOnly: dateOnly
        )
    }

    func patch(
        for exam: ImagingExam,
        calendar: Calendar = .current,
        dateOnly: Bool = DateOnlyInput.isOpen()
    ) -> ImagingExamPatch? {
        guard let modality else { return nil }
        return ImagingExamPatch(
            from: exam,
            modality: modality,
            day: dayKey(calendar: calendar),
            side: side,
            bodyPart: bodyPart,
            facility: facility,
            requestingDoctor: requestingDoctor,
            conclusion: conclusion,
            documentIds: documentIds,
            dateOnly: dateOnly
        )
    }

    /// Caps a text at the server's bound while typing.
    static func capped(_ text: String, at limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)) : text
    }
}
