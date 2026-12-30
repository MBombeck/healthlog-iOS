import SwiftUI

/// What one import did, with the uploads that were refused kept for a retry.
struct DocumentImportReport: Equatable {
    let outcome: DocumentImportOutcome
    let refused: [DocumentUploadDraft]
    let stored: [DocumentStoredFile]
}

extension DocumentsStore {
    /// Stores every draft one after the other, then says what happened to all
    /// of them, the files that never became a draft included. The upload sheet
    /// and a drop on the vault both import through here.
    func importAll(
        _ drafts: [DocumentUploadDraft],
        unreadable: Int,
        onStored: ((DocumentStoredFile) -> Void)? = nil
    ) async -> DocumentImportReport {
        var stored: [DocumentStoredFile] = []
        var refused: [DocumentUploadDraft] = []
        var reasons: [DocumentOperationError] = []
        for draft in drafts {
            switch await uploadReturningId(draft) {
            case let .failure(reason):
                reasons.append(reason)
                refused.append(draft)
            case let .success(file):
                stored.append(file)
                onStored?(file)
            }
        }
        return DocumentImportReport(
            outcome: DocumentImportOutcome(
                selected: drafts.count + unreadable,
                uploaded: stored.count,
                unreadable: unreadable,
                failures: reasons
            ),
            refused: refused,
            stored: stored
        )
    }
}

/// Takes PDFs and pictures dragged onto the documents page and stores them,
/// one drop at a time. The list stays where it is; the page shows the running
/// upload and hears what came of it.
struct DocumentDropUpload: ViewModifier {
    let store: DocumentsStore?
    /// The condition a file is linked to when the vault was opened from it.
    let episodeId: String?
    let isEnabled: Bool
    @Binding var isImporting: Bool
    let onFinished: (DocumentImportReport) -> Void

    @State private var isTargeted = false

    private var takesDrops: Bool {
        isEnabled && store != nil && !isImporting
    }

    func body(content: Content) -> some View {
        content
            .dropDestination(for: DroppedDocument.self) { files, _ in
                guard takesDrops, !files.isEmpty else { return false }
                isImporting = true
                Task { await importFiles(files) }
                return true
            } isTargeted: { isTargeted = $0 }
            .hlDropHint("documents.drop.hint", systemImage: "arrow.down.doc", isShown: isTargeted && takesDrops)
    }

    private func importFiles(_ files: [DroppedDocument]) async {
        defer { isImporting = false }
        guard let store else { return }
        let accepted = store.usage?.acceptedExtensions ?? []
        let intake = await DocumentDropIntake.drafts(
            from: files,
            acceptedExtensions: accepted.isEmpty ? DocumentUploadSheet.fallbackExtensions : accepted,
            episodeId: episodeId
        )
        let report = await store.importAll(intake.drafts, unreadable: intake.unreadable)
        onFinished(report)
    }
}
