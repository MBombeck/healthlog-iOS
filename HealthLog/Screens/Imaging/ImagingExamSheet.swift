import SwiftUI

/// Add or edit an imaging exam: one form with two titles, as on the web
/// (`imaging-sheet.tsx`). Type and day are required; the report and the
/// pictures are vault documents, picked from the vault or uploaded here (filed
/// as `IMAGING` on the exam day, AI read held back), and saving writes the
/// links. A new exam keeps its idempotency key for the life of the sheet, so a
/// retry after a lost answer records it once. A file uploaded here that the
/// exam does not keep (the sheet is discarded, or the file unlinked before
/// saving) goes to the vault's trash, so nothing is left behind (#1672).
struct ImagingExamSheet: View {
    @Environment(\.appContainer) private var container

    let store: ImagingStore
    /// `nil` adds an exam.
    let exam: ImagingExam?
    let permissions: ImagingPermissions

    @State private var draft: ImagingExamDraft
    @State private var initial: ImagingExamDraft
    @State private var filing = RecordFiling<ImagingExamCreate, ImagingExam>()
    @State private var saveError: String?
    /// Names of files picked or uploaded in this sheet, by id.
    @State private var added: [String: ImagingLinkedFile] = [:]
    @State private var showUpload = false
    /// The files this sheet put into the vault itself.
    @State private var uploads = ImagingSheetUploads()

    init(store: ImagingStore, exam: ImagingExam?, permissions: ImagingPermissions) {
        self.store = store
        self.exam = exam
        self.permissions = permissions
        let start = ImagingExamDraft(exam: exam)
        _draft = State(initialValue: start)
        _initial = State(initialValue: start)
    }

    private var isEditing: Bool {
        exam != nil
    }

    private var documentsOn: Bool {
        container?.moduleGate.isEnabled(.inboundDocuments) != false
    }

    var body: some View {
        HLSheetScaffold(
            isEditing ? "imaging.editTitle" : "imaging.createTitle",
            action: isEditing
                ? .save(isEnabled: draft.canSave) { await save() }
                : .add(isEnabled: draft.canSave) { await save() },
            // A file already uploaded is input too: the sheet asks before
            // it is thrown away, and a swipe cannot lose it.
            isDirty: draft != initial || !uploads.isEmpty,
            onClose: discardUploads
        ) {
            Form {
                fieldsSection
                textSection
                if documentsOn {
                    documentsSection
                }
                if let saveError {
                    Section { HLFormErrorText(saveError) }
                        .hlFormRowSurface()
                }
            }
            .hlPageMargins()
            .accessibilityIdentifier("imaging.sheet")
            .sheet(isPresented: $showUpload) {
                if let documents = container?.documentsStore {
                    DocumentUploadSheet(
                        store: documents,
                        preselectedEpisodeId: nil,
                        preset: .imaging(day: draft.dayKey()),
                        onStored: { file in
                            uploads.note(file)
                            if added[file.id] == nil {
                                added[file.id] = ImagingLinkedFile(id: file.id, label: nil, date: draft.dayKey())
                            }
                            draft.link(file.id)
                        }
                    )
                }
            }
        }
    }

    // MARK: - Sections

    private var fieldsSection: some View {
        Section {
            Picker(selection: $draft.modality) {
                if draft.modality == nil {
                    Text("imaging.form.choose").tag(ImagingModality?.none)
                }
                ForEach(ImagingModality.known) { modality in
                    Text(modality.label).tag(ImagingModality?.some(modality))
                }
                // A type this build does not know stays selectable as itself.
                if case let .unrecognized(raw)? = exam?.modality {
                    Text(ImagingModality.unrecognized(raw).label).tag(ImagingModality?.some(.unrecognized(raw)))
                }
            } label: {
                HLRowTitle("imaging.form.modality")
            }
            .accessibilityIdentifier("imaging.field.modality")
            DatePicker(selection: $draft.day, in: ImagingPresentation.pickerRange(), displayedComponents: [.date]) {
                HLRowTitle("imaging.form.date")
            }
            .accessibilityIdentifier("imaging.field.date")
            HLFormField("imaging.form.bodyPart") {
                TextField(text: capped(\.bodyPart, ImagingTextLimit.bodyPart), prompt: Text(verbatim: "")) { Text("imaging.form.bodyPart") }
                    .accessibilityIdentifier("imaging.field.bodyPart")
            }
            Picker(selection: $draft.side) {
                Text("imaging.form.sideNone").tag(ImagingSide?.none)
                ForEach(ImagingSide.allCases) { side in
                    Text(side.label).tag(ImagingSide?.some(side))
                }
            } label: {
                HLRowTitle("imaging.form.side")
            }
        }
        .hlFormRowSurface()
    }

    private var textSection: some View {
        Section {
            HLFormField("imaging.form.facility") {
                TextField(text: capped(\.facility, ImagingTextLimit.facility), prompt: Text(verbatim: "")) { Text("imaging.form.facility") }
            }
            HLFormField("imaging.form.requestingDoctor") {
                TextField(text: capped(\.requestingDoctor, ImagingTextLimit.requestingDoctor), prompt: Text(verbatim: "")) {
                    Text("imaging.form.requestingDoctor")
                }
            }
            HLFormField("imaging.form.conclusion") {
                TextField(text: capped(\.conclusion, ImagingTextLimit.conclusion), prompt: Text("Optional"), axis: .vertical) {
                    Text("imaging.form.conclusion")
                }
                .lineLimit(2 ... 8)
                .accessibilityIdentifier("imaging.field.conclusion")
            }
        }
        .hlFormRowSurface()
    }

    @ViewBuilder
    private var documentsSection: some View {
        let files = linkedFiles
        Section {
            ForEach(files) { file in
                ImagingFileRow(file: file)
                    .hlSwipeDelete(.undoable { draft.unlink(file.id) })
            }
            if permissions.canPickDocuments {
                HLSettingsActionRow(title: "imaging.form.pick", presents: .push) {
                    ImagingDocumentPickerScreen(selected: draft.documentIds) { file, isOn in
                        if isOn {
                            added[file.id] = file
                            draft.link(file.id)
                        } else {
                            draft.unlink(file.id)
                        }
                    }
                }
                .accessibilityIdentifier("imaging.documents.pick")
            }
            if permissions.canUploadDocuments {
                HLSettingsActionRow(title: "imaging.form.upload", presents: .sheet) { showUpload = true }
                    .accessibilityIdentifier("imaging.documents.upload")
            }
        } header: {
            HLSectionHeader("imaging.form.documents")
        }
        .hlFormRowSurface()
    }

    /// The linked files the sheet can name, in link order: the exam's own
    /// visible ones and the ones added here. Hidden files stay linked.
    private var linkedFiles: [ImagingLinkedFile] {
        let own = Dictionary(
            (exam?.documents ?? []).filter(\.isVisible).map { ($0.id, ImagingLinkedFile($0)) },
            uniquingKeysWith: { first, _ in first }
        )
        return draft.documentIds.compactMap { own[$0] ?? added[$0] }
    }

    private func capped(_ path: WritableKeyPath<ImagingExamDraft, String>, _ limit: Int) -> Binding<String> {
        Binding(
            get: { draft[keyPath: path] },
            set: { draft[keyPath: path] = ImagingExamDraft.capped($0, at: limit) }
        )
    }

    // MARK: - Save

    /// `true` when the exam went out and the sheet may close.
    private func save() async -> Bool {
        saveError = nil
        let saved: ImagingExam? = if let exam {
            if let patch = draft.patch(for: exam) { await store.update(exam, patch) } else { nil }
        } else if let body = draft.createBody() {
            await filing.save(body) {
                await store.create($0, attempt: $1)
            } amend: { landed in
                if let patch = draft.patch(for: landed) { await store.update(landed, patch) } else { nil }
            }
        } else {
            nil
        }
        guard saved != nil else {
            saveError = store.lastError ?? String(localized: "imaging.saveFailed")
            return false
        }
        cleanUp(keeping: draft.documentIds)
        return true
    }

    /// The sheet is thrown away: every file uploaded here goes.
    private func discardUploads() {
        cleanUp(keeping: [])
    }

    /// Trashes the files uploaded here that the exam does not keep. Runs
    /// past the sheet's close, so it is not tied to the view.
    private func cleanUp(keeping linked: [String]) {
        let ids = uploads.leftBehind(keeping: linked)
        guard !ids.isEmpty, let repository = container?.documentsRepo else { return }
        let documents = container?.documentsStore
        Task {
            await ImagingSheetUploads.trash(ids, using: repository)
            await documents?.load()
        }
    }
}

/// A file filed against an exam or a vaccination, as a row can name it.
struct ImagingLinkedFile: Identifiable, Hashable {
    let id: String
    let label: String?
    /// A calendar day (``CalendarDate``).
    let date: String?

    init(id: String, label: String?, date: String?) {
        self.id = id
        self.label = label
        self.date = date
    }

    init(_ document: ImagingExamDocument) {
        self.init(id: document.id, label: document.label, date: document.date)
    }

    var title: String {
        label ?? String(localized: "documents.card.untitled")
    }

    var dateText: String? {
        date.map { HLDateFormat.calendarDate($0) }
    }
}

/// One file in the sheet or on the record's page: its name over its filing
/// day.
struct ImagingFileRow: View {
    let file: ImagingLinkedFile
    var kind = DocumentKind.imaging

    var body: some View {
        HLRow(
            title: Text(verbatim: file.title),
            detail: file.dateText.map { Text(verbatim: $0) }
        ) {
            HLRowGlyph(symbol: DocumentKindMeta.icon(kind))
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("imaging.document.row")
    }
}
