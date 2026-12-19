import SwiftUI

/// One visit: when, where and with whom, its kind and status, then the reason
/// and the outcome in full, as written, with every line break kept. No inner
/// scroll box and no "show more": a checklist for the waiting room is read
/// top to bottom on the page itself.
///
/// Read-only. Pushed on its own it heads itself with the system title; beside
/// the list (``VisitsScreen`` on a wide window) it takes a column header.
struct VisitDetailScreen: View {
    let store: VisitsStore
    let visitID: String
    var isEmbedded = false

    private var visit: Visit? {
        store.visit(id: visitID)
    }

    var body: some View {
        HLPage {
            if let visit {
                if isEmbedded {
                    HLColumnHeader(verbatim: VisitsPresentation.title(visit), titleIdentifier: "visits.detail.title")
                }
                VisitDetailContent(visit: visit)
            } else if store.isLoading || !store.hasLoaded {
                HLInlineProgress()
                    .hlStateFreeArea()
            } else {
                HLEmptyState(icon: VisitsPresentation.symbol, title: "visits.notFound")
                    .hlStateFreeArea()
                    .accessibilityIdentifier("visits.detail.notFound")
            }
        }
        .navigationTitle(Text(verbatim: isEmbedded ? "" : visit.map(VisitsPresentation.title) ?? String(localized: "visits.title")))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("visits.detail")
        .task(id: visitID) {
            if !store.hasLoaded { await store.load() }
        }
    }
}

/// The body of the visit page, shared by the pushed page and the column.
struct VisitDetailContent: View {
    let visit: Visit

    var body: some View {
        HLCard {
            HLFactGroup {
                HLFactRow("visits.field.date", value: HLDateFormat.dateTime(visit.occurredAt))
                if let practice = VisitsPresentation.trimmed(visit.practitioner?.practice) {
                    HLFactRow("visits.field.practice", value: practice)
                }
                if let name = VisitsPresentation.trimmed(visit.practitioner?.name) {
                    HLFactRow("visits.field.doctor", value: name)
                }
                if let specialty = VisitsPresentation.trimmed(visit.practitioner?.specialty) {
                    HLFactRow("visits.field.specialty", value: specialty)
                }
                HLFactRow("visit.form.kind", value: VisitsPresentation.kindName(visit.kind))
                if let status = VisitsPresentation.statusName(visit.status) {
                    HLFactRow("visit.form.status", value: status)
                }
            }
        }
        .accessibilityIdentifier("visits.detail.facts")
        if let reason = VisitsPresentation.note(visit.reason) {
            HLSectionHeader("visits.field.reason", rank: .area)
            HLCard {
                VisitNoteText(text: reason)
            }
            .accessibilityIdentifier("visits.detail.reason")
        }
        if let outcome = VisitsPresentation.note(visit.outcome) {
            HLSectionHeader("visits.field.outcome", rank: .area)
            HLCard {
                VisitNoteText(text: outcome)
            }
            .accessibilityIdentifier("visits.detail.outcome")
        }
    }
}

/// A reason or an outcome: the whole text as plain prose, line breaks as
/// typed, never cut off, selectable for copying. Markdown is not parsed: a
/// "- " list reads as written, and a stray asterisk in a dose never turns
/// into emphasis.
struct VisitNoteText: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .hlText(.prose)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }
}
