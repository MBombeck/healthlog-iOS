import SwiftUI

/// One imaging exam: the day and who did and requested it, the person's own
/// summary, then the report and pictures filed against it, each opening in the
/// vault. Edit and delete (with a question) in the page's menu while the
/// record allows MANAGE on the labs section; without it the page is read-only.
/// The page reads its exam itself, so one that is not in the list yet opens as
/// well.
///
/// Pushed on its own it heads itself with the system title; beside the list
/// (``ImagingScreen`` on a wide window) it takes a column header and its
/// actions stand in the list's bar.
struct ImagingExamDetailScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appContainer) private var container

    let store: ImagingStore
    let examID: String
    let permissions: ImagingPermissions
    var isEmbedded = false

    @State private var editing: ImagingExam?
    /// What reading the exam on its own came to; `nil` until it answered.
    @State private var answer: RecordRefreshResult?

    private var exam: ImagingExam? {
        store.exam(id: examID)
    }

    var body: some View {
        HLPage {
            if let exam {
                if isEmbedded {
                    HLColumnHeader(verbatim: exam.title, titleIdentifier: "imaging.detail.title")
                }
                ImagingExamDetailContent(exam: exam, documentsOn: container?.moduleGate.isEnabled(.inboundDocuments) != false)
                if let error = store.lastError {
                    HLFormErrorText(error)
                }
            } else {
                RecordUnreadState(
                    answer: answer,
                    icon: ImagingSymbols.module,
                    goneTitle: "imaging.notFound",
                    goneIdentifier: "imaging.detail.notFound",
                    retry: read
                )
            }
        }
        .navigationTitle(Text(verbatim: isEmbedded ? "" : exam?.title ?? String(localized: "imaging.title")))
        .navigationBarTitleDisplayMode(.inline)
        .hlPageActions(isEmbedded ? .none : Self.actions(exam: exam, permissions: permissions, store: store, edit: {
            editing = exam
        }, deleted: { dismiss() }))
        .hlDeleteConfirmation()
        .accessibilityIdentifier("imaging.detail")
        .task(id: examID) { await read() }
        .sheet(item: $editing) { exam in
            ImagingExamSheet(store: store, exam: exam, permissions: permissions)
        }
    }

    private func read() async {
        let result = await store.refresh(id: examID)
        guard !Task.isCancelled else { return }
        answer = result
    }

    /// Edit and delete in one menu; none without MANAGE.
    static func actions(
        exam: ImagingExam?,
        permissions: ImagingPermissions,
        store: ImagingStore,
        edit: @escaping () -> Void,
        deleted: @escaping @MainActor () -> Void
    ) -> HLTabHeaderActions {
        guard let exam, permissions.canManage else { return .none }
        return [
            .more(identifier: "imaging.detail.menu") {
                Button("imaging.editTitle", systemImage: "pencil", action: edit)
                    .accessibilityIdentifier("imaging.detail.edit")
                HLDeleteMenuItem(.confirmed(title: "imaging.deleteTitle", message: "imaging.deleteDescription") {
                    if await store.delete(exam) { deleted() }
                })
            }
        ]
    }
}

/// The body of the exam page, shared by the pushed page and the column.
struct ImagingExamDetailContent: View {
    let exam: ImagingExam
    let documentsOn: Bool

    var body: some View {
        HLCard {
            HLFactGroup {
                HLFactRow("imaging.form.date", value: ImagingPresentation.day(exam))
                if let facility = exam.facility {
                    HLFactRow("imaging.form.facility", value: facility)
                }
                if let doctor = exam.requestingDoctor {
                    HLFactRow("imaging.form.requestingDoctor", value: doctor)
                }
            }
        }
        .accessibilityIdentifier("imaging.detail.facts")
        if let conclusion = exam.conclusion {
            HLSectionHeader("imaging.form.conclusion", rank: .area)
            HLCard {
                HLProseBlock(conclusion)
            }
            .accessibilityIdentifier("imaging.detail.conclusion")
        }
        let files = ImagingPresentation.visibleDocuments(exam).map(ImagingLinkedFile.init)
        if documentsOn, !files.isEmpty {
            HLSectionHeader("imaging.form.documents", rank: .area)
            HLCard(layout: .rows) {
                ForEach(files) { file in
                    ImagingFileRow(file: file)
                        .hlRowLink {
                            RelatedRecordDestination(
                                link: RelatedLink(kind: .document, recordID: file.id, label: file.title, date: file.date)
                            )
                        }
                }
            }
            .accessibilityIdentifier("imaging.detail.documents")
        }
    }
}
