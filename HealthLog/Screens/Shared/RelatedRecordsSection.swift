import Observation
import SwiftUI

/// The "Related" section at the end of a lab
/// result, document, illness episode or medication page.
///
/// The server resolves `related` (v1.43+) and lists only kinds whose module is
/// on and that the caller's sharing grant covers, so the module and grant path
/// lives there: what is not allowed never arrives. The section shows nothing
/// when the list is empty or absent (an older server), one row per record with
/// its label and date otherwise. A kind with a page in the app (lab result,
/// document, episode, medication) opens it in the same navigation stack; a
/// visit or a vaccination has none and is not a link.
struct RelatedRecordsSection: View {
    let links: [RelatedLink]

    var body: some View {
        if !links.isEmpty {
            HLCard("related.title", layout: .rows) {
                ForEach(links) { link in
                    RelatedRecordRow(link: link)
                }
            }
        }
    }
}

/// One related record: its kind's symbol, the label, the date as the detail
/// line. A record with a page opens it as a whole row, without a chevron;
/// navigation is a view push inside whatever stack hosts the page.
struct RelatedRecordRow: View {
    let link: RelatedLink

    var body: some View {
        if link.kind.opensInApp {
            label
                .hlRowLink { RelatedRecordDestination(link: link) }
                .accessibilityIdentifier("related.row.\(link.kind.rawValue)")
        } else {
            label
                .accessibilityIdentifier("related.row.\(link.kind.rawValue)")
        }
    }

    private var label: some View {
        HLRow(
            title: Text(verbatim: link.label),
            detail: RelatedRecordFormat.date(link.date, kind: link.kind).map { Text(verbatim: $0) }
        ) {
            HLRowGlyph(symbol: link.kind.icon)
        }
        .accessibilityLabel(Text(verbatim: RelatedRecordFormat.spokenLabel(link)))
    }
}

/// Pure presentation helpers, kept apart so tests can pin them.
enum RelatedRecordFormat {
    /// The row's date in the user's date preference. The server sends every
    /// date as an ISO instant (`related.ts`), but some of them stand for a
    /// calendar date: a dose date (UTC midnight), a medication's start
    /// (`@db.Date`), a document's filing date and a lab reading that states
    /// only its day (noon UTC, older rows UTC midnight). Those show the day
    /// they state in every zone (``CalendarDate``); read in the device zone
    /// they fell on the day before west of UTC, and from UTC+12 on the day
    /// after. A visit and an episode onset are moments and show on their day
    /// in the device zone. A bare day key is a calendar date. `nil` without a
    /// date; an unreadable value is shown as sent rather than dropped.
    static func date(_ raw: String?, kind: RelatedLink.Kind, calendar: Calendar = .current) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        guard let instant = ISO8601DateFormatter.fractional.date(from: raw) ?? ISO8601DateFormatter.plain.date(from: raw) else {
            return HLDateFormat.calendarDate(raw, calendar: calendar)
        }
        if isCalendarDate(instant, kind: kind) {
            return HLDateFormat.calendarDate(ofStored: instant, calendar: calendar)
        }
        return HLDateFormat.instantDate(instant, calendar: calendar)
    }

    /// A day key (`YYYY-MM-DD`) as a calendar date, an instant as the instant.
    /// For values that carry no kind (a nutrient day, an energy day).
    static func date(_ raw: String?, calendar: Calendar = .current) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        if let instant = ISO8601DateFormatter.fractional.date(from: raw) ?? ISO8601DateFormatter.plain.date(from: raw) {
            return HLDateFormat.instantDate(instant, calendar: calendar)
        }
        return HLDateFormat.calendarDate(raw, calendar: calendar)
    }

    /// Whether a kind's date names a calendar date rather than a moment.
    /// A medication or a document without a date of its own falls back to
    /// its creation instant, so for those (and a lab reading) only an anchor
    /// reads as a date.
    static func isCalendarDate(_ instant: Date, kind: RelatedLink.Kind) -> Bool {
        switch kind {
        case .vaccination: true
        case .medication, .document, .labResult: CalendarDate.isAnchor(instant)
        case .encounter, .conditionEpisode: false
        }
    }

    /// What VoiceOver reads: the kind, the record's label, its date.
    static func spokenLabel(_ link: RelatedLink) -> String {
        [kindName(link.kind), link.label, date(link.date, kind: link.kind)]
            .compactMap(\.self)
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    static func kindName(_ kind: RelatedLink.Kind) -> String {
        switch kind {
        case .labResult: String(localized: "related.kind.labResult")
        case .encounter: String(localized: "related.kind.encounter")
        case .document: String(localized: "related.kind.document")
        case .conditionEpisode: String(localized: "related.kind.conditionEpisode")
        case .medication: String(localized: "related.kind.medication")
        case .vaccination: String(localized: "related.kind.vaccination")
        }
    }
}

/// The related list for a page whose own read does not carry it
/// (an episode and a medication are opened from their list rows). The page
/// holds this in `@State`, starts ``load(_:)`` from its `.task`, and puts
/// ``RelatedRecordsLoadedSection`` at its end.
///
/// No list, no section: an older server, an empty list, offline (the page's
/// sync footer already says so) and a refusal (`403`, the module or the grant)
/// all show nothing. Any other failure shows the heading with one sentence and
/// "Retry", and a value the server did not send is never shown.
@MainActor
@Observable
final class RelatedRecordsModel {
    enum State: Equatable {
        case idle
        case loaded([RelatedLink])
        case failed
    }

    private(set) var state: State = .idle
    @ObservationIgnored private var fetch: (@MainActor () async throws -> [RelatedLink]?)?

    func load(_ fetch: @escaping @MainActor () async throws -> [RelatedLink]?) async {
        self.fetch = fetch
        await reload()
    }

    func reload() async {
        guard let fetch else { return }
        do {
            let links = try await fetch() ?? []
            state = .loaded(links)
        } catch {
            state = Self.stateAfter(error) ?? state
        }
    }

    /// `nil` keeps the current state (a cancelled read changes nothing).
    nonisolated static func stateAfter(_ error: Error) -> State? {
        if error is CancellationError { return nil }
        switch error as? HLError {
        case .canceled: return nil
        case .offline, .unauthorized, .moduleDisabled: return .loaded([])
        case let .server(status, _, _) where status == 403 || status == 404: return .loaded([])
        default: return .failed
        }
    }
}

struct RelatedRecordsLoadedSection: View {
    let model: RelatedRecordsModel

    var body: some View {
        switch model.state {
        case .idle:
            EmptyView()
        case let .loaded(links):
            RelatedRecordsSection(links: links)
        case .failed:
            HLCard("related.title") {
                VStack(alignment: .leading, spacing: HLSpace.sm) {
                    HLEmptyNote("related.loadFailed")
                    HLButton(HLControlWord.retry.key, variant: .secondary) {
                        Task { await model.reload() }
                    }
                    .accessibilityIdentifier("related.retry")
                }
            }
        }
    }
}
