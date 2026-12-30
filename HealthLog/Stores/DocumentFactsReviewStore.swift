import Foundation
import Observation

/// The review of what a document states (#291): the facts still waiting,
/// each with the person's decision, and the one confirm that carries them out.
/// Until then nothing is written anywhere, and no AI is asked.
@MainActor
@Observable
final class DocumentFactsReviewStore {
    enum Phase: Equatable {
        case loading
        case ready
        case failed
    }

    private(set) var phase: Phase = .loading
    private(set) var isSaving = false
    /// `var` because the review binds into each fact's fields.
    var rows: [DocumentFactDraft] = []
    /// Said when the confirm itself did not go through.
    private(set) var message: String?
    /// What the last confirm wrote (`labResult`, `illnessEpisode`,
    /// `medication`), for the lists that show it.
    private(set) var writtenRecords: Set<String> = []

    let documentId: String
    @ObservationIgnored private let documents: DocumentsStore
    @ObservationIgnored private let markers: @MainActor () -> [BiomarkerDTO]
    @ObservationIgnored private let labs: @MainActor () -> [LabResultDTO]
    @ObservationIgnored private let loadLabs: @MainActor () async -> Void
    @ObservationIgnored private let filesUndatedByDocument: Bool
    /// The lab values the person keeps, with the ones this review added.
    private var kept: [LabReadingKey] = []

    /// - Parameter filesUndatedByDocument: see
    ///   ``DocumentsRepository/filesUndatedByDocument(defaults:)``.
    init(
        documentId: String,
        documents: DocumentsStore,
        markers: @escaping @MainActor () -> [BiomarkerDTO] = { [] },
        labs: @escaping @MainActor () -> [LabResultDTO] = { [] },
        loadLabs: @escaping @MainActor () async -> Void = {},
        filesUndatedByDocument: Bool = DocumentsRepository.filesUndatedByDocument()
    ) {
        self.documentId = documentId
        self.documents = documents
        self.markers = markers
        self.labs = labs
        self.loadLabs = loadLabs
        self.filesUndatedByDocument = filesUndatedByDocument
    }

    var isDirty: Bool {
        rows.contains(where: \.isTouched)
    }

    /// Something is decided, and everything taken over is complete.
    var canConfirm: Bool {
        phase == .ready
            && rows.contains { $0.decision != .later }
            && !rows.contains { $0.decision == .approve && $0.missing != nil }
    }

    func marker(id: String?) -> BiomarkerDTO? {
        id.flatMap { id in markers().first { $0.id == id } }
    }

    /// The markers to choose from, the server's suggestions for `row` first.
    func markers(for row: DocumentFactDraft, matching query: String) -> [BiomarkerDTO] {
        let found = markers().matching(query)
        let suggested = Set(row.fact.suggestions.map(\.biomarkerId))
        return found.filter { suggested.contains($0.id) } + found.filter { !suggested.contains($0.id) }
    }

    private func mixesSamples(_ name: String, markerId: String?) -> Bool {
        guard let marker = marker(id: markerId) else { return false }
        return LabScanStore.mixesSpecimens(printed: LabScanStore.PrintedAnalyte(name: name), marker: marker)
    }

    /// The lab values that are kept already, or stand further up in this
    /// document: the lab scan's rule (``LabReadingKey``).
    var repeatedIDs: Set<String> {
        var known = kept
        var repeated: Set<String> = []
        for row in rows where row.fact.factType == .observation {
            let key = row.readingKey
            if known.contains(where: key.isSameReading) { repeated.insert(row.id) }
            if row.decision != .reject { known.append(key) }
        }
        return repeated
    }

    // MARK: - Load

    /// Reads the facts fresh, so what was decided elsewhere is not offered,
    /// and the lab values with them, so a value kept already is recognised.
    func load() async {
        phase = .loading
        do {
            let detail = try await documents.detail(id: documentId)
            if InboundDocumentDetail.pendingFacts(in: detail.facts).contains(where: { $0.factType == .observation }) {
                await loadLabs()
            }
            kept = labs().compactMap { LabReadingKey($0) }
            show(detail)
            phase = .ready
        } catch is CancellationError {
            // The sheet closed or the session changed; nothing to say here.
        } catch {
            phase = .failed
        }
    }

    /// Lists what the server still holds as pending. A fact that is on the
    /// list already keeps what the person entered and decided.
    private func show(_ detail: InboundDocumentDetail) {
        let day = detail.document.reportDate ?? detail.document.documentDate
        let listed = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        rows = InboundDocumentDetail.pendingFacts(in: detail.facts).map { fact in
            if var row = listed[fact.id] {
                row.rebase(on: fact)
                return row
            }
            return DocumentFactDraft(
                fact: fact,
                documentDay: day,
                mixesSamples: mixesSamples(fact.summaryLabel ?? "", markerId: fact.biomarkerId),
                filesUndatedByDocument: filesUndatedByDocument
            )
        }
        let repeated = repeatedIDs
        for index in rows.indices where listed[rows[index].id] == nil && repeated.contains(rows[index].id) {
            rows[index].startOpen()
        }
    }

    // MARK: - Confirm

    /// Corrects what the person changed, then sends every decision at once.
    /// Returns `true` when all of it is carried out; a fact that did not go
    /// stays, with its reason, and so does everything left open.
    ///
    /// An answer that does not come says nothing about what the server did, so
    /// the document is read again before anything is called "not saved": a
    /// value that arrived must not be entered a second time.
    func confirm() async -> Bool {
        guard canConfirm, !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        message = nil
        writtenRecords = []
        let decided = rows.filter { $0.decision != .later }.map(\.id)
        decided.forEach { note(nil, on: $0) }
        var carriedOut: Set<String> = []
        do {
            carriedOut = try await send(decided)
        } catch is CancellationError {
            return false
        } catch {
            message = String(localized: "documents.review.confirmFailed")
            carriedOut = await (try? reread()) ?? []
        }
        guard carriedOut.isSuperset(of: decided) else {
            // Facts that are gone without a decision: the document was read
            // anew elsewhere, and the list now shows what it says today.
            if !rows.contains(where: { $0.failure != nil }) {
                message = String(localized: "documents.review.confirmFailed")
            }
            return false
        }
        message = nil
        return true
    }

    /// Sends the corrections and the decisions about `ids`, and returns the
    /// ones that are carried out.
    private func send(_ ids: [String]) async throws -> Set<String> {
        var decisions: [DocumentFactDecision] = []
        var isStale = false
        for id in ids {
            switch try await saveCorrection(of: id) {
            case .saved: if let decision = decision(about: id) { decisions.append(decision) }
            case .refused: note(.notSaved, on: id)
            case .superseded: isStale = true
            }
        }
        var carriedOut: Set<String> = []
        if !decisions.isEmpty {
            let result = try await documents.confirmFacts(documentId: documentId, decisions: decisions)
            carriedOut = settle(result)
            // What became of a fact the answer does not name, only the
            // document says.
            let answered = result.answeredIDs
            isStale = isStale || decisions.contains { !answered.contains($0.factId) }
        }
        if isStale {
            try await carriedOut.formUnion(reread())
        }
        return carriedOut
    }

    private func decision(about id: String) -> DocumentFactDecision? {
        guard let row = rows.first(where: { $0.id == id }) else { return nil }
        return row.wireDecision(joinsSamples: mixesSamples(row.fields.name, markerId: row.fields.biomarkerId))
    }

    private enum Correction {
        case saved
        /// The server does not take the values; the other facts can still go.
        case refused
        /// The fact was decided before (`409`) or is gone (`404`).
        case superseded
    }

    /// Only an answer about this very fact is held against it; a lost
    /// connection or a closed session ends the whole confirm.
    private func saveCorrection(of id: String) async throws -> Correction {
        guard let row = rows.first(where: { $0.id == id }), row.decision == .approve, let fields = row.correction else {
            return .saved
        }
        do {
            let saved = try await documents.editFact(documentId: documentId, factId: id, fields: fields)
            if let index = rows.firstIndex(where: { $0.id == id }) { rows[index].rebase(on: saved) }
            return .saved
        } catch let HLError.server(status, _, _) where status == 404 || status == 409 {
            return .superseded
        } catch let HLError.server(status, _, _) where status == 400 || status == 422 {
            return .refused
        }
    }

    /// Takes every carried-out decision off the list and returns their ids;
    /// what was refused stays with its reason.
    private func settle(_ result: DocumentFactConfirmResult) -> Set<String> {
        var refused = Dictionary(
            result.failed.map { ($0.factId, DocumentFactDraft.Failure(reason: $0.reason)) },
            uniquingKeysWith: { first, _ in first }
        )
        for id in result.needsReview {
            refused[id] = .notSaved
        }
        for (id, failure) in refused {
            note(failure, on: id)
        }
        noteWritten(Dictionary(result.approved.map { ($0.factId, $0.recordType) }, uniquingKeysWith: { first, _ in first }))
        let carriedOut = Set(result.approved.map(\.factId)).union(result.rejected)
        rows.removeAll { carriedOut.contains($0.id) }
        return carriedOut
    }

    /// Reads the document again and returns the facts that are decided there,
    /// by an answer that got lost or on another device. The rest keeps what
    /// the person entered.
    private func reread() async throws -> Set<String> {
        let detail = try await documents.detail(id: documentId)
        let decided = detail.facts.filter { $0.status != .pending }
        noteWritten(Dictionary(
            decided.compactMap { fact in fact.committedRecordType.map { (fact.id, $0) } },
            uniquingKeysWith: { first, _ in first }
        ))
        if rows.contains(where: { row in decided.contains { $0.id == row.id } }) {
            // The page behind the review still shows them as open.
            documents.factsRevision &+= 1
        }
        show(detail)
        return Set(decided.map(\.id))
    }

    /// Remembers what became of the listed facts, by the record each one
    /// turned into, before they leave the list.
    private func noteWritten(_ records: [String: String]) {
        for row in rows {
            guard let record = records[row.id] else { continue }
            writtenRecords.insert(record)
            if row.fact.factType == .observation { kept.append(row.readingKey) }
        }
    }

    private func note(_ failure: DocumentFactDraft.Failure?, on id: String) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].failure = failure
    }
}
