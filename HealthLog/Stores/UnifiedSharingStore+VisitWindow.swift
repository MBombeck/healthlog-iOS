import Foundation

/// **1.5 VISIT** — the sharing surface opened from "Nächster Termin" with the
/// visit's window preset (`preparation.from` to `.to`).
///
/// The window is a preset, not a second period: it rides on every output that
/// can carry a range (the PDF on the server and on the device, the package,
/// the link's `rangeStart`) and leaves the saved profile's `rangeDays` alone.
/// FHIR cannot carry one (`$everything` is scoped by the saved profile), so
/// choosing FHIR drops the preset rather than producing a file for a different
/// stretch than the one on screen. Choosing a look-back does the same.
public extension UnifiedSharingStore {
    /// Forms whose request carries the window.
    static func formTakesWindow(_ form: OutputForm) -> Bool {
        form != .fhir
    }

    /// Preset the window, as "visit.next.report" does. Ignored
    /// for a form that cannot carry it; kept while no form is chosen.
    func presetWindow(_ window: ReportWindow?) {
        self.window = (outputForm.map(Self.formTakesWindow) ?? true) ? window : nil
    }

    /// Whether the report can print the questions of a visit at all.
    internal var offersVisitQuestions: Bool {
        areVisitQuestionsOpen() && offeredLeaves.contains(VisitQuestionsContract.reportLeaf)
    }

    /// Ticks the questions of the visit the report was opened from, once the
    /// choices are known. Shown ticked, so they can be taken out like any
    /// other entry.
    internal func offerVisitQuestions(of visit: EncounterDTO) {
        guard offersVisitQuestions else { return }
        reportVisits = [ReportVisit(visit)]
        reportVisitID = visit.id
        if !isChosen(VisitQuestionsContract.reportLeaf) { toggle(VisitQuestionsContract.reportLeaf) }
    }

    /// The booked visits with open questions. Without one chosen the soonest
    /// stands; the one the report was opened from stays.
    internal func takeReportVisits(_ visits: [EncounterDTO]) {
        let chosen = reportVisits.first { $0.id == reportVisitID }
        var found = visits.filter(\.hasOpenQuestions).map(ReportVisit.init)
        if let chosen, !found.contains(where: { $0.id == chosen.id }) { found.insert(chosen, at: 0) }
        reportVisits = found
        if chosen == nil { reportVisitID = found.first?.id }
    }

    /// `encounterId` of a report and of a link: the visit whose open questions
    /// go in, whatever the period is. Without it the server takes the visits
    /// of the period's last day, which is today.
    internal var visitQuestionsEncounterID: String? {
        offersVisitQuestions && isChosen(VisitQuestionsContract.reportLeaf) ? reportVisitID : nil
    }

    /// `true` when the server refused the output because the visit is gone.
    /// It leaves the choice, so the next try does not meet the same answer.
    @discardableResult
    internal func dropsReportVisit(after error: any Error) -> Bool {
        guard case let HLError.server(_, code, _) = error,
              code == "export.encounter.unknown" || code == "share-link.encounter.unknown" else { return false }
        reportVisits.removeAll { $0.id == reportVisitID }
        reportVisitID = reportVisits.first?.id
        return true
    }

    /// The period card's choice: a look-back of `days`, which ends the preset.
    func chooseLookBack(_ days: Int) {
        window = nil
        periodDays = days
    }

    /// The preset as instants in this store's calendar, stopped at now.
    var windowInterval: DateInterval? {
        window?.interval(calendar: calendar, now: now())
    }

    /// `range` for the export route: the preset window when there is one,
    /// else the look-back.
    var exportRange: HealthRecordExportRequest.Range {
        window?.exportRange(calendar: calendar, now: now()) ?? HealthRecordExportRequest.Range(days: periodDays)
    }
}

/// A booked visit whose open questions a report can print.
struct ReportVisit: Equatable, Identifiable {
    let id: String
    /// When and where, as "Nächster Termin" names it.
    let title: String

    init(_ visit: EncounterDTO) {
        id = visit.id
        title = [HLDateFormat.dateTime(visit.occurredAt), NextVisitFormat.practiceLine(visit.practitioner)]
            .compactMap(\.self).joined(separator: ", ")
    }
}

extension EncounterDTO {
    var hasOpenQuestions: Bool {
        questions?.contains { !$0.done } == true
    }
}
