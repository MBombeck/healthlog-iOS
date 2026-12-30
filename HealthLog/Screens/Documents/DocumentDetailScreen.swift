import SwiftUI

/// Detail for a single stored document: an inline preview, editable metadata
/// (title / kind via a menu / filing date via an inline DatePicker), condition-
/// link editing (replace-set), the optional AI-assist card (suggest / summarise /
/// per-document chat), a download/share affordance, and soft-delete with undo.
/// When indexing is possible the document is content-indexed silently on open —
/// there is no user-facing "indexieren" button.
///
/// Beside the documents list the same page stands as a column
/// (``isEmbedded``), every part of it included.
///
/// Metadata edits commit inline (on submit / on change) — like the web sheet —
/// so there is no dirty-guard here; the edits persist immediately.
struct DocumentDetailScreen: View {
    @Environment(\.appContainer) private var container
    @Environment(\.dismiss) private var dismiss
    @Environment(AuthStore.self) private var authStore: AuthStore?

    let store: DocumentsStore
    let documentId: String
    /// The page stands beside the documents list: its name heads the column,
    /// and its bar and sheets belong to the documents screen.
    let isEmbedded: Bool
    /// Whether opening the page reads the document for the search and the
    /// chat (``autoIndexIfNeeded()``). Off while the page only stands beside
    /// the list and nobody has chosen the document.
    let indexesOnOpen: Bool
    /// Where the documents screen keeps the open sheet of an embedded page.
    private let externalSheet: Binding<DocumentPageSheet?>?
    @State private var ownSheet: DocumentPageSheet?
    /// The list snapshot, painted instantly while the full detail loads.
    @State var document: InboundDocument
    @State var isLoading = true
    @State var actionError: String?
    @State var availableEpisodes: [IllnessEpisodeDTO] = []
    /// The detail's staged facts — kept so the review row and the "N
    /// Laborwerte" jump can count them without a second request.
    @State var facts: [ExtractedFact] = []
    /// The staged facts may leave part of the document out.
    @State var extractionIncomplete = false
    /// Why the automatic read produced nothing to show yet.
    @State var readNotice: DocumentReadNotice?
    /// Related records from the detail read (`nil` from an older server).
    @State var related: [RelatedLink] = []
    /// The visits this document may belong to, asked once its related records
    /// are read and name none.
    @State private var visitSuggestions = VisitSuggestions.none
    @State private var hasReadRelated = false
    /// Server 1.51: the imaging exams the document is filed against.
    @State var imagingLinks: [DocumentImagingLink] = []
    /// Server 1.50.0: the read of lab values without AI is running.
    @State var isReadingLabValues = false
    /// What that read left to say: nothing found, or it failed.
    @State var labValuesMessage: String?
    /// The `/api/version` feature keys the app reads (``ServerFeatureKeys``);
    /// observed, so the lab-values read appears once the server names its key.
    /// Through ``ObservedDefaultsString``, not `@AppStorage`: the dotted key
    /// ran the whole page on every write to the user defaults.
    var serverFeatureKeys: String? {
        ServerFeatureKeys.observed.value
    }

    // Inline metadata edit state. The filing date is edited directly via an
    // inline DatePicker (defaults to the stored date, else today).
    @State var titleDraft = ""
    @State var filingDate = Date()
    /// M2 — the day the picker was last set to from the document, so only a
    /// pick by the person writes (opening a dateless document used to stamp
    /// today).
    @State var syncedDayKey: String?
    /// M2 — the title is saved when its field loses focus, not only on Return.
    @FocusState var titleFocused: Bool

    /// Guards the silent auto-index so it fires at most once per detail open.
    @State var didAttemptAutoIndex = false

    // Vault Phase 2 — AI-assist + content-index state (all screen-local /
    // session-only; suggestion drafts + summaries are never persisted).
    @State var suggestion: DocumentSuggestion?
    @State var suggestApplied = DocumentAssistApplied()
    @State var isSuggesting = false
    @State var suggestError: String?
    @State var summary: DocumentSummary?
    @State var summaryMode: DocumentSummaryMode?
    @State var isSummarising = false
    @State var summaryError: String?

    init(
        store: DocumentsStore,
        documentId: String,
        initialDocument: InboundDocument,
        isEmbedded: Bool = false,
        indexesOnOpen: Bool = true,
        externalSheet: Binding<DocumentPageSheet?>? = nil
    ) {
        self.store = store
        self.documentId = documentId
        self.isEmbedded = isEmbedded
        self.indexesOnOpen = indexesOnOpen
        self.externalSheet = externalSheet
        _document = State(initialValue: initialDocument)
        _titleDraft = State(initialValue: initialDocument.title ?? "")
    }

    var body: some View {
        HLPage {
            // The order of the reference pages: the document itself in
            // place of a figure, then what was read from it (summary, the
            // AI actions, the lab values), then the background: the
            // editable details, the linked conditions, related records.
            if isEmbedded {
                columnHeader
            }
            DocumentPreviewView(store: store, document: document, followsPageHeight: isEmbedded)
            summarySection
            ocrFailedNote
            if aiAssistEnabled, showsAssistActions {
                assistCard
            }
            labValuesSection
            HLSectionHeader("documents.detail.section.details", rank: .area)
            metadataCard
            conditionsCard
            DocumentImagingExamsCard(links: imagingLinks)
            if visitSuggestionDay != nil, !visitSuggestions.candidates.isEmpty {
                DocumentVisitSuggestionCard(documentID: documentId, candidates: visitSuggestions.candidates) { await reload() }
            }
            RelatedRecordsSection(links: RelatedLinks.excludingEpisodes(
                related,
                linkedOn: Set(document.conditionLinks.map(\.episodeId))
            ))
            if let actionError {
                HLFormErrorText(actionError)
            }
        }
        .modifier(DocumentPageChrome(
            isEmbedded: isEmbedded,
            title: document.resolvedTitle ?? String(localized: "documents.card.untitled"),
            actions: isEmbedded ? .none : pageActions,
            sheet: $ownSheet,
            store: store
        ) { newIds in
            Task { await applyConditionLinks(newIds) }
        })
        .task { await onAppear() }
        .onChange(of: indexesOnOpen) { _, indexes in
            guard indexes else { return }
            Task { await autoIndexIfNeeded() }
        }
        .visitSuggestions(day: visitSuggestionDay, into: $visitSuggestions)
        // A confirmed review, opened here or by the documents screen.
        .onChange(of: store.factsRevision) { Task { await reload() } }
        .onChange(of: listedRevision) { _, revision in
            guard let revision, revision != document.updatedAt else { return }
            Task { await reload() }
        }
    }

    /// The day to look for a visit around; `nil` while the related records are
    /// not read, once they name a visit, and for anyone but the record's owner
    /// (``VisitPermissions/canFileDirectly``).
    private var visitSuggestionDay: Date? {
        guard hasReadRelated, !related.contains(where: { $0.kind == .encounter }),
              VisitPermissions.current(authStore).canFileDirectly else { return nil }
        return CalendarDate.localDay(document.displayDate)
    }

    /// The open sheet: the documents screen's while the page is embedded.
    var pageSheet: Binding<DocumentPageSheet?> {
        externalSheet ?? $ownSheet
    }

    /// Whether the viewer may read values from the document and confirm them:
    /// the record's owner and the guardian of a managed profile.
    var reviewsFacts: Bool {
        guard let authStore, case let .authenticated(user) = authStore.phase else { return true }
        return user.accountAccess.reviewsDocumentFacts
    }

    /// The document's name and facts as the head of its column.
    private var columnHeader: some View {
        let said = DocumentRowContent(document: document, isProcessing: false, isReady: false)
        return HLColumnHeader(verbatim: said.title, subtitle: said.detail, titleIdentifier: "documents.pane.title")
    }

    /// When the list's copy of an embedded document last changed. Something
    /// outside the page (the finished read of a new upload, the conditions
    /// sheet, an edit of several documents) moves it, and the page reads
    /// itself again.
    private var listedRevision: String? {
        guard isEmbedded else { return nil }
        return store.documents.first { $0.id == documentId }?.updatedAt
    }

    private var pageActions: HLTabHeaderActions {
        Self.actions(
            document: document,
            shareFile: DocumentShareFile(document: document, store: store) {
                actionError = String(localized: "documents.detail.downloadError")
            },
            canAsk: canAskDocument,
            ask: { ownSheet = .questions(about: document, repository: store.repository) },
            delete: { await performDelete() }
        )
    }

    var uploadedText: String {
        let template = String(localized: "documents.detail.uploadedMeta")
        return String(format: template, DocumentFormat.mediumDate(document.createdAt), DocumentFormat.bytes(document.byteSize))
    }

    // MARK: - Phase 2 assist gate

    /// The AI-assist affordances (suggest / summarise) render only when BOTH
    /// halves of the gate hold: the server offers assist (`assistAvailable` from
    /// usage — a document-scan provider is configured) AND the user has granted
    /// exact server-mediated document consent (current provider/scope + account
    /// session). No new per-module toggle — `.none`, on-device-only, and BYO
    /// users see nothing because those modes do not authorize server document AI.
    /// Reading both here in a SwiftUI body establishes observation, so the area
    /// appears/disappears live when consent or server availability changes.
    var aiAssistEnabled: Bool {
        Self.aiAssistEnabled(store: store, container: container)
    }

    /// The server's `documentAi` capability (`/api/auth/me` `ai`).
    /// Unknown container (previews) reads as available, like the module reads.
    var documentAICapable: Bool {
        container?.aiCapabilityGate.isAvailable(.documentAi) ?? true
    }

    /// The content-search index affordances gate on the same AI consent plus the
    /// server's `contentIndex.enabled` (a vision provider is configured). This is
    /// also iOS's "auto-read is on" signal: when it holds, the document is
    /// indexed silently on open and the server's background summary is expected.
    var contentIndexEnabled: Bool {
        store.contentIndexEnabled && (container?.documentExternalAIConsentGranted ?? false) && documentAICapable
    }

    /// Whether the labs module is on — gates the "N Laborwerte" jump (web
    /// `labsModuleEnabled`). Unknown container ⇒ treated as on, like the rest of
    /// the app's module reads.
    var labsModuleEnabled: Bool {
        container?.moduleGate.isEnabled(.labs) != false
    }

    /// **Wave 4.3 collapse rule.** The web hides its whole AI action box when
    /// auto-read is on and nothing is pending to review, so the content under
    /// the preview starts straight with the summary + fields
    /// (`document-ai-section.tsx` returns `null`). iOS is AUTO-ONLY by operator
    /// decision — there is no "Mit KI lesen" button to fall back to — so the row
    /// collapses only once the persisted summary has actually LANDED. That keeps
    /// the calm web shape in the normal case while never stranding a user whose
    /// auto-read failed or has not run yet: no summary ⇒ the manual actions stay
    /// reachable. Anything pending (a suggestion under review, an open
    /// summary/text panel, an assist error) always keeps the row open.
    var showsAssistActions: Bool {
        if suggestion != nil || summaryMode != nil || suggestError != nil { return true }
        let autoReadSettled = contentIndexEnabled && document.resolvedSummary != nil
        return !autoReadSettled
    }

    /// The per-document Q&A entry point. Promoted out of the buried assist-card
    /// row into the toolbar so it reads as a first-class action, like
    /// the web's footer "Ask the Coach". The sheet itself stays the bespoke
    /// `DocumentChatSheet` — the platform-native stand-in for the web's coach
    /// drawer. Gated on the assist/consent gate AND a content index (the indexed
    /// text is the grounding; the server refuses an un-indexed document).
    var canAskDocument: Bool {
        aiAssistEnabled && document.hasContentIndex
    }

    // MARK: - Lifecycle

    private func onAppear() async {
        syncEditState(from: document)
        await loadEpisodes()
        await reload()
        await autoIndexIfNeeded()
    }

    func reload() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let detail = try await store.detail(id: documentId)
            document = detail.document
            if isEmbedded {
                // The bar beside the list reads the list's copy: a finished
                // read offers the chat there at once.
                store.replaceDocument(detail.document)
            }
            facts = detail.facts
            extractionIncomplete = detail.extractionIncomplete
            related = detail.related?.items ?? []
            hasReadRelated = detail.related != nil
            imagingLinks = detail.imagingLinks ?? []
            syncEditState(from: detail.document)
        } catch {
            if DocumentsRepository.isModuleDisabled(error) {
                await leave()
            } else {
                actionError = String(localized: "documents.detail.loadError")
            }
        }
    }

    /// Silently content-index the document the first time its detail opens, so
    /// full-text search covers it without any user-facing "indexieren" button.
    /// Only runs when indexing is possible (a vision provider is configured AND
    /// the app's remote-AI consent is granted — `contentIndexEnabled`), and only
    /// when the body is not yet indexed. Any failure is swallowed: this is a
    /// quiet background nicety, never a surfaced error. On success the detail is
    /// re-read so the flipped `hasContentIndex` unlocks the chat affordance.
    ///
    /// A document the server found too large to read
    /// (`lastIndexOutcome: resource-limit`) is not tried again. A busy reader
    /// or a read cut off before any value replaces the spinner with one
    /// sentence (``DocumentReadNotice``); every other failure stays quiet.
    private func autoIndexIfNeeded() async {
        guard indexesOnOpen, !didAttemptAutoIndex else { return }
        didAttemptAutoIndex = true
        guard contentIndexEnabled, !document.hasContentIndex, !document.isTooLargeToRead else { return }
        do {
            _ = try await store.indexContent(id: documentId)
            readNotice = nil
            await reload()
        } catch {
            // Best-effort only — search simply won't cover this document yet.
            readNotice = DocumentReadNotice.from(error: error)
        }
    }

    private func loadEpisodes() async {
        guard let illness = container?.illnessStore else { return }
        if illness.episodes.isEmpty {
            await illness.load()
        }
        availableEpisodes = illness.episodes
    }

    func syncEditState(from document: InboundDocument) {
        // A reload while the title is being typed keeps what was typed.
        if !titleFocused {
            titleDraft = document.title ?? ""
        }
        if let date = document.documentDate, let parsed = Self.parseDay(date) {
            filingDate = parsed
        } else {
            filingDate = Self.pickerDay(forLocal: Date())
        }
        syncedDayKey = Self.formatDay(filingDate)
    }

    /// Whether a picked day is a change to write: not the stored day and not
    /// the day the picker was only set to from the document.
    nonisolated static func shouldCommitDay(picked: String, stored: String?, synced: String?) -> Bool {
        picked != stored && picked != synced
    }

    // MARK: - Actions

    private func performDelete() async {
        await store.delete(document, undoMessage: String(localized: "documents.toast.deleted"))
        dismiss()
    }

    /// The module went off under the page: a pushed page goes back, a column
    /// lets the documents screen show why.
    private func leave() async {
        if isEmbedded {
            await store.load()
        } else {
            dismiss()
        }
    }

    func applyConditionLinks(_ ids: Set<String>) async {
        if let detail = await store.updateMetadata(id: documentId, .episodeIds(Array(ids))) {
            document = detail.document
        } else {
            actionError = String(localized: "documents.detail.saveError")
        }
    }

    // MARK: - Helpers

    /// The wire's calendar day, `yyyy-MM-dd` in UTC.
    private static let wireDay = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()

    /// M2 — the zone the filing-date picker runs in. The wire day sits at
    /// UTC midnight; a picker in the device zone showed it a day early west
    /// of UTC and, across a DST change, wrote the day before the one picked.
    nonisolated static let filingPickerTimeZone: TimeZone = .gmt

    /// The local calendar day of `date`, as the picker's UTC midnight.
    nonisolated static func pickerDay(forLocal date: Date, calendar local: Calendar = .current) -> Date {
        var picker = Calendar(identifier: .gregorian)
        picker.timeZone = filingPickerTimeZone
        let day = CalendarDate.pickedParts(date, calendar: local)
        return picker.date(from: day) ?? date
    }

    nonisolated static func parseDay(_ raw: String) -> Date? {
        try? Date(String(raw.prefix(10)), strategy: wireDay)
    }

    nonisolated static func formatDay(_ date: Date) -> String {
        date.formatted(wireDay)
    }
}
