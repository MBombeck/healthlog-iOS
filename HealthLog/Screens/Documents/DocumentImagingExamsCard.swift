import SwiftUI

/// The imaging exams a document is filed against (server 1.51, #227),
/// the web's read-only chips on the document's links row: one row per exam
/// with its kind, body part and side over the exam day, oldest first as the
/// server sends them. A row opens the exam while the imaging page is
/// available here (``ImagingModule``); otherwise it only names it. The link
/// is changed from the exam, not here.
struct DocumentImagingExamsCard: View {
    let links: [DocumentImagingLink]

    @Environment(\.appContainer) private var container
    @Environment(AuthStore.self) private var authStore: AuthStore?

    private var opensExams: Bool {
        ImagingModule.isAvailable(modules: container?.moduleGate.modules, featureKeys: ServerFeatureKeys.observed.value)
    }

    private var permissions: ImagingPermissions {
        guard let authStore, case let .authenticated(user) = authStore.phase else { return .owner }
        return ImagingPermissions(active: user.accountAccess.active)
    }

    var body: some View {
        if !links.isEmpty {
            HLCard("documents.detail.imagingExams", layout: .rows) {
                ForEach(links) { link in
                    if opensExams, let store = container?.imagingStore {
                        row(link)
                            .hlRowLink {
                                ImagingExamDetailScreen(store: store, examID: link.examId, permissions: permissions)
                            }
                    } else {
                        row(link)
                    }
                }
            }
            .accessibilityIdentifier("documents.detail.imagingExams")
        }
    }

    private func row(_ link: DocumentImagingLink) -> some View {
        HLRow(
            title: Text(verbatim: link.title),
            detail: Text(verbatim: ImagingPresentation.day(link))
        ) {
            HLRowGlyph(symbol: ImagingSymbols.module)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("documents.detail.imagingExam")
    }
}
