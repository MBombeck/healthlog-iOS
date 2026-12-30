import SwiftUI

/// One visit: when, where and with whom, its kind and status, then the reason
/// and the outcome in full, as written, with every line break kept. No inner
/// scroll box and no "show more": a checklist for the waiting room is read
/// top to bottom on the page itself. At the end what is filed against it, each
/// record opening its own page.
///
/// Edit and delete in the page's menu while the record allows MANAGE on the
/// profile section; without it the page is read-only. A delete can be taken
/// back. Pushed on its own it heads itself with the system title; beside the
/// list (``VisitsScreen`` on a wide window) it takes a column header and its
/// actions stand in the list's bar.
struct VisitDetailScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AuthStore.self) private var authStore: AuthStore?

    let store: VisitsStore
    let visitID: String
    var isEmbedded = false

    @State private var editing: VisitSheetTarget?
    /// What reading the visit on its own came to; `nil` until it answered.
    @State private var answer: RecordRefreshResult?

    private var visit: Visit? {
        store.visit(id: visitID)
    }

    private var permissions: VisitPermissions {
        .current(authStore)
    }

    var body: some View {
        HLPage {
            if let visit {
                if isEmbedded {
                    HLColumnHeader(verbatim: VisitsPresentation.title(visit), titleIdentifier: "visits.detail.title")
                }
                VisitDetailContent(visit: visit)
                if VisitQuestionsCard.isShown(
                    for: visit,
                    canEdit: permissions.canManage,
                    hasUnsaved: !store.refusedQuestions(for: visitID).isEmpty,
                    isOpen: ServerFeatureKeys.isOpen(VisitQuestionsContract.featureKey, in: ServerFeatureKeys.observed.value)
                ) {
                    VisitQuestionsCard(store: store, visit: visit, canEdit: permissions.canManage)
                }
                RelatedRecordsSection(links: VisitsPresentation.related(visit))
                if let error = store.lastError {
                    HLFormErrorText(error)
                }
            } else {
                RecordUnreadState(
                    answer: answer,
                    icon: VisitsPresentation.symbol,
                    goneTitle: "visits.notFound",
                    goneIdentifier: "visits.detail.notFound",
                    retry: read
                )
            }
        }
        .navigationTitle(Text(verbatim: isEmbedded ? "" : visit.map(VisitsPresentation.title) ?? String(localized: "visits.title")))
        .navigationBarTitleDisplayMode(.inline)
        .hlPageActions(isEmbedded ? .none : Self.actions(visit: visit, permissions: permissions, store: store, edit: {
            editing = .edit(visitID)
        }, deleted: { dismiss() }))
        .hlDeleteConfirmation()
        .accessibilityIdentifier("visits.detail")
        .task(id: visitID) { await read() }
        .sheet(item: $editing) { target in
            VisitSheet(store: store, target: target)
        }
    }

    private func read() async {
        answer = await store.refresh(id: visitID)
    }

    /// Edit and delete in one menu; none without MANAGE.
    static func actions(
        visit: Visit?,
        permissions: VisitPermissions,
        store: VisitsStore,
        edit: @escaping () -> Void,
        deleted: @escaping @MainActor () -> Void
    ) -> HLTabHeaderActions {
        guard let visit, permissions.canManage else { return .none }
        return [
            .more(identifier: "visits.detail.menu") {
                Button("visit.form.editTitle", systemImage: "pencil", action: edit)
                    .accessibilityIdentifier("visits.detail.edit")
                HLDeleteMenuItem(.undoable {
                    if await store.delete(visit) { deleted() }
                })
            }
        ]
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
                if let site = VisitsPresentation.bodySite(visit) {
                    HLFactRow("visits.field.bodySite", value: site)
                }
                if let status = VisitsPresentation.statusName(visit.status) {
                    HLFactRow("visit.form.status", value: status)
                }
                if let series = visit.series {
                    HLFactRow(
                        "series.form.series",
                        value: TreatmentSeriesWording.title(series.title),
                        detail: TreatmentSeriesWording.session(series)
                    )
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
