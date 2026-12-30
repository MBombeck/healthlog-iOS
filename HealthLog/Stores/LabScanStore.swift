import CoreGraphics
import Foundation
import ImageIO
import Observation

#if canImport(UIKit)
    import UIKit
#endif

/// One reviewable row in the lab-scan review screen.
///
/// Every field is a **string** rather than a parsed value, because this is an
/// editing surface: the user retypes what the OCR got wrong, and a half-typed
/// "7," must survive a keystroke without collapsing to `nil`. Parsing back to
/// numbers happens once, at commit.
///
/// ``idempotencyKey`` is minted ONCE, when the row is created from the scan —
/// not at save time. That is the whole point of the previously-dead
/// `LabsRepository.createLab(idempotencyKey:)` seam: if a batch of 14 rows
/// partially fails and the user taps Save again, the 6 rows that already
/// reached the server are re-POSTed under their ORIGINAL keys and the server
/// dedupes them, instead of landing a second copy.
struct LabScanRow: Identifiable {
    let id = UUID()
    /// Rows start included; the user switches off anything they don't want.
    var isIncluded = true
    var analyte: String
    var resultType: LabResultType
    /// The numeric reading as an editable string.
    var value: String
    /// The qualitative reading ("negativ") as an editable string.
    var qualitativeText: String
    var unit: String
    /// The person switched on "No unit" (the unity `"1"`). Never
    /// set by the scan itself: only a person asserts that a value has no unit.
    var noUnit = false
    var referenceLow: String
    var referenceHigh: String
    /// The reference window exactly as the report printed it, from a
    /// server read; sent back on commit so a worded range is not lost.
    var referenceText: String?
    /// The unit the linked marker is tracked in.
    var markerUnit: String?
    /// The report prints another unit than the marker's, on a row that has no
    /// other place to say so (``LabScanRow/unitReading`` is a server read's).
    private(set) var showsPrintedUnit = false
    /// The marker's further units with their factors (server read, 1.51);
    /// `nil` when the server sent none. See ``unitReading``.
    var markerUnits: [BiomarkerUnitFactor]?
    /// A server commit needs a unit on every numeric reading.
    var requiresUnit = false
    /// Set when the analyte resolved to a marker in the user's catalog — then
    /// the server resolves unit + range and the local fields are read-only.
    var biomarkerId: String?
    /// The OCR/parse was structurally weak — surfaced as `labs.scan.flag.lowConfidence`.
    var isLowConfidence: Bool
    /// Another row in this batch (or an already-stored result on the same day)
    /// carries the same analyte — surfaced as `labs.scan.flag.duplicate`.
    var isDuplicate = false
    /// The sample the paper states for this reading; `nil` is blood.
    let specimen: LabSpecimen?
    /// The row is linked to a marker of another sample, so its name must not
    /// become another spelling of that marker.
    var joinsSamples = false
    /// Why the last save refused this row, as the sentence shown under it.
    var refusal: String?
    /// The verbatim OCR line, shown under the row so the user can compare
    /// against the paper.
    let rawLine: String
    /// Stable across retries — see the type doc.
    let idempotencyKey = IdempotencyKey()

    var isLinked: Bool {
        biomarkerId != nil
    }

    /// Links the row to a marker, or back to the name on the report (`nil`).
    /// What was read stays; the marker brings its unit.
    mutating func link(to marker: BiomarkerDTO?) {
        biomarkerId = marker?.id
        markerUnit = marker?.unit
        markerUnits = requiresUnit ? marker?.units : nil
        joinsSamples = marker.map { $0.specimen != specimen } ?? false
        refusal = nil
        let printed = unit.trimmingCharacters(in: .whitespaces)
        showsPrintedUnit = !requiresUnit && !printed.isEmpty
            && marker.map { !LabUnit.sameSpelling(printed, $0.unit) } ?? false
    }

    /// A row is committable when it has an analyte (or a catalog link) and a
    /// result of the selected kind.
    var isCommittable: Bool {
        let hasName = isLinked || !analyte.trimmingCharacters(in: .whitespaces).isEmpty
        switch resultType {
        case .numeric:
            let hasUnit = !requiresUnit || LabUnit.wire(typed: unit, noUnit: noUnit) != nil || markerUnit != nil
            return hasName && hasUnit && LocaleDecimalParser.parse(value) != nil
        case .qualitative:
            return hasName && !qualitativeText.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    init(candidate: LabScanCandidate, biomarkerId: String?, isLowConfidence: Bool) {
        specimen = LabSpecimen.of(name: candidate.analyte, line: candidate.rawLine, section: candidate.section)
        analyte = specimen?.naming(candidate.analyte) ?? candidate.analyte
        resultType = candidate.isQualitative ? .qualitative : .numeric
        value = candidate.value.map { Self.editableNumber($0) } ?? ""
        qualitativeText = candidate.valueText ?? ""
        // A bare "1" read off the page is not a person saying "no
        // unit". The field starts empty and the row is flagged for a look,
        // so nothing goes out as the unity unless the switch is turned on.
        let readUnity = LabUnit.isUnity(candidate.unit)
        unit = readUnity ? "" : candidate.unit ?? ""
        referenceLow = candidate.referenceLow.map { Self.editableNumber($0) } ?? ""
        referenceHigh = candidate.referenceHigh.map { Self.editableNumber($0) } ?? ""
        self.biomarkerId = biomarkerId
        self.isLowConfidence = isLowConfidence || readUnity
        rawLine = candidate.rawLine
    }

    /// Render a parsed number back into the user's locale so the review field
    /// shows "7,4" on a German phone and "7.4" on an English one — the field is
    /// read back through `LocaleDecimalParser`, so the two must agree. Every
    /// digit read off the page stands there, because it is also what gets
    /// saved: a 0.00042 is not a 0.0004.
    static func editableNumber(_ value: Double) -> String {
        RecordedNumber.entryText(value)
    }
}

/// `@MainActor @Observable` store driving the lab-report scan flow:
/// **scan → recognise → parse → review → batch commit**.
///
/// **Everything before the commit is on-device.** VisionKit captures the page,
/// Vision recognises tables and text, ``LabReportTableParser`` (or, without a
/// table, ``LabReportParser``) extracts candidate rows. No
/// server round-trip, no external AI, and therefore no consent gate — the AI
/// consent receipt (`AppContainer+AIConsentGate`) governs calls that leave the
/// device, and this flow makes none. Only the rows the user explicitly keeps
/// are written, through the normal `LabsStore` → `LabsRepository` → Outbox path.
///
/// **The review step is the feature.** OCR misreads decimal separators and
/// confuses units routinely; committing parsed readings without a human pass
/// would inject wrong numbers into a health record. So ``rows`` is editable and
/// individually rejectable, and ``commit()`` writes nothing that the user did
/// not leave switched on.
@MainActor
@Observable
final class LabScanStore {
    /// Where the flow currently is. The sheet renders one step per case.
    enum Step: Equatable {
        /// Pick a source (camera / photo library).
        case chooser
        /// OCR + parse running.
        case processing
        /// Rows parsed — the user reviews, edits, rejects.
        case review
        /// Batch commit in flight.
        case saving
    }

    /// A user-facing failure. Each maps to one of the pre-translated
    /// `labs.scan.error.*` strings.
    enum Failure: Equatable {
        case camera
        case load
        case noText
        case noRows
        case platform
        case generic
        /// A server read ended without rows; its own sentence.
        case server(LabsOCRFailure)

        var messageKey: String {
            switch self {
            case .camera: "labs.scan.error.camera"
            case .load: "labs.scan.error.load"
            case .noText: "labs.scan.error.noText"
            case .noRows: "labs.scan.error.noRows"
            case .platform: "labs.scan.error.platform"
            case .generic: "labs.scan.error.generic"
            case let .server(failure): failure.messageKey
            }
        }

        /// The already-localized message for this failure.
        var message: String {
            String(localized: String.LocalizationValue(messageKey))
        }
    }

    private(set) var step: Step = .chooser
    private(set) var failure: Failure?
    /// The reviewable rows. `var` (not `private(set)`) because the review screen
    /// binds directly into each row's fields — that IS the editing surface.
    var rows: [LabScanRow] = []
    /// One sample date for the whole report (`labs.scan.review.batchDate`). A
    /// paper panel is one blood draw; asking per row would be absurd.
    var takenAt = Date.now
    /// The upper bound for the date picker — a draw cannot be in the future.
    let takenAtBound = Date.now
    /// Set after a partial batch commit: the already-localized summary.
    private(set) var saveSummary: String?

    /// Where the rows came from. A server read commits through
    /// `POST /api/labs/ocr/commit`; an on-device read row by row as before.
    enum Origin: Equatable {
        case device
        case server
    }

    private(set) var origin: Origin = .device
    /// The limits a server read ran into, one calm line each.
    private(set) var readLimits: [LabsOCRLimitLine] = []
    /// Set by the sheet when the server can read reports.
    var ocrRepository: LabsOCRRepository?
    /// One commit key per body, so saving the same rows again reuses it.
    private var commitKeys: [LabsOCRCommitRequest: IdempotencyKey] = [:]

    private let labsStore: LabsStore
    private let ocr: MedicationOCRService
    /// Finds the tables on a page; injected so tests need no Vision.
    private let tableReader: @Sendable (CGImage, CGImagePropertyOrientation) async -> [LabReportTable]

    /// - Parameters:
    ///   - labsStore: the surface's existing store — the commit goes through it
    ///     so optimistic insert, Outbox enqueue, and the threshold nudge all
    ///     behave exactly as they do for a hand-entered value.
    ///   - ocr: the shared on-device text recogniser. It is named for the
    ///     medication-package flow it shipped for, but it is a plain
    ///     `VNRecognizeTextRequest` wrapper configured de-DE + en-US — exactly
    ///     what a German lab report needs. Reusing it beats a copy that would
    ///     drift.
    init(
        labsStore: LabsStore,
        ocr: MedicationOCRService = MedicationOCRService(),
        tableReader: @escaping @Sendable (CGImage, CGImagePropertyOrientation) async -> [LabReportTable] = {
            await LabReportTableReader.tables(in: $0, orientation: $1)
        }
    ) {
        self.labsStore = labsStore
        self.ocr = ocr
        self.tableReader = tableReader
    }

    var includedCount: Int {
        rows.filter { $0.isIncluded && $0.isCommittable }.count
    }

    var canCommit: Bool {
        step == .review && includedCount > 0
    }

    // MARK: - Scan intake

    #if canImport(UIKit)
        /// Recognise + parse the scanned pages. Called from the VisionKit
        /// callback and from the photo-library picker.
        func ingest(images: [UIImage]) async {
            guard !images.isEmpty else {
                report(.load)
                return
            }
            step = .processing
            failure = nil
            var hasText = false
            var candidates: [LabScanCandidate] = []
            for image in images {
                let lines = await recognisedLines(in: [image])
                let tables = await tables(in: image)
                hasText = hasText || !lines.isEmpty || !tables.isEmpty
                candidates += LabReportTableParser.readings(tables: tables, lines: lines)
            }
            guard hasText else {
                report(.noText)
                return
            }
            ingest(candidates: candidates)
        }

        private func tables(in image: UIImage) async -> [LabReportTable] {
            guard let cgImage = image.cgImage else { return [] }
            return await tableReader(cgImage, CGImagePropertyOrientation(uiOrientation: image.imageOrientation))
        }

        /// The text Vision reads off the pages, on the device. Also the input
        /// of a server read in `text` mode, where only this text leaves.
        func recognisedLines(in images: [UIImage]) async -> [String] {
            var lines: [String] = []
            for image in images {
                do {
                    let result = try await ocr.recognise(image)
                    lines.append(contentsOf: result.observations.map(\.text))
                } catch MedicationOCRError.noTextRecognised {
                    continue
                } catch {
                    HLLog.ui.error("LabScanStore: OCR failed for one page")
                    continue
                }
            }
            return lines
        }
    #endif

    /// Parse an already-recognised transcript into review rows. Split out from
    /// the image path so the parse → review wiring is exercisable without
    /// VisionKit.
    func ingest(lines: [String]) {
        ingest(candidates: LabReportParser.parse(lines: lines))
    }

    /// The readings of all pages, from tables or lines, into the review list.
    func ingest(candidates: [LabScanCandidate]) {
        guard !candidates.isEmpty else {
            report(.noRows)
            return
        }
        rows = candidates.map { candidate in
            let match = Self.match(
                analyte: candidate.analyte,
                rawLine: candidate.rawLine,
                section: candidate.section,
                in: labsStore.biomarkers
            )
            var row = LabScanRow(candidate: candidate, biomarkerId: nil, isLowConfidence: candidate.needsReview)
            row.link(to: match.biomarkerId.flatMap(marker(id:)))
            if let canonical = match.canonicalName {
                // Tier-2: the OCR'd spelling matched a catalogue slug but the
                // user has no such marker yet. Post the CANONICAL name so the
                // server mints "LDL-Cholesterin", not "LDL Chol." — which is
                // exactly what `BiomarkerExplainer.canonicalDisplayName` was
                // written for and never called with.
                row.analyte = canonical
            }
            let printed = PrintedAnalyte(name: candidate.analyte, line: candidate.rawLine, section: candidate.section)
            return flaggedAcrossSamples(row, printed: printed)
        }
        flagDuplicates()
        origin = .device
        readLimits = []
        failure = nil
        step = .review
    }

    /// A server read is under way.
    func beginServerRead() {
        failure = nil
        saveSummary = nil
        step = .processing
    }

    /// The rows a server read proposed, into the same review list.
    /// The server's own marker match wins; the local one fills the gap.
    /// `lines` is the text read on this device, where that is what went out:
    /// it still holds the headings the server's rows lost.
    func ingest(server result: LabsOCRExtractResult, lines: [String] = []) {
        guard !result.rows.isEmpty else {
            report(.noRows)
            return
        }
        if let date = Self.reportDate(result.reportDate, notAfter: takenAtBound) { takenAt = date }
        let sections = LabReportParser.sections(of: result.rows.map(\.analyte), in: lines)
        rows = zip(result.rows, sections).map { proposed, section in
            let local = Self.match(analyte: proposed.analyte, section: section.heading, in: labsStore.biomarkers)
            let printed = PrintedAnalyte(name: proposed.analyte, section: section.heading)
            if let marker = proposed.biomarkerId.flatMap(marker(id:)), Self.mixesSpecimens(printed: printed, marker: marker) {
                // The server's match put one sample under another's marker.
                var row = LabScanRow(server: proposed, biomarkerId: nil, specimen: printed.specimen)
                row.link(to: local.biomarkerId.flatMap(self.marker(id:)))
                return flaggedAcrossSamples(row, printed: printed)
            }
            var row = LabScanRow(
                server: proposed,
                biomarkerId: proposed.biomarkerId ?? local.biomarkerId,
                specimen: printed.specimen
            )
            if row.biomarkerId == nil, let canonical = local.canonicalName { row.analyte = canonical }
            if row.markerUnits == nil, proposed.markerUnit != nil, let id = row.biomarkerId {
                row.markerUnits = marker(id: id)?.units
            }
            row.joinsSamples = row.biomarkerId.flatMap(marker(id:)).map { $0.specimen != row.specimen } ?? false
            row.isLowConfidence = row.isLowConfidence || section.isUnsure
            return flaggedAcrossSamples(row, printed: printed)
        }
        flagDuplicates()
        origin = .server
        readLimits = LabsOCRLimitLine.lines(for: result)
        failure = nil
        step = .review
    }

    // MARK: - Further units (server 1.51, #221)

    /// The store the units sheet saves through.
    var labs: LabsStore {
        labsStore
    }

    /// The catalog marker a row is linked to.
    func marker(id: String) -> BiomarkerDTO? {
        labsStore.biomarkers.first { $0.id == id }
    }

    /// The markers a row can be linked to by hand: all the person keeps, found
    /// by name, other spelling or panel.
    func markers(matching query: String) -> [BiomarkerDTO] {
        labsStore.biomarkers.matching(query)
    }

    /// After the units sheet saved: every row of a server read takes its
    /// marker's units as the catalog now holds them, so a unit just added
    /// converts on every row of that marker in that unit.
    func refreshMarkerUnits() {
        for index in rows.indices where rows[index].markerUnits != nil {
            guard let id = rows[index].biomarkerId, let units = marker(id: id)?.units else { continue }
            rows[index].markerUnits = units
        }
    }

    /// Abandon the parsed batch and go back to the source chooser.
    func retake() {
        rows = []
        failure = nil
        saveSummary = nil
        readLimits = []
        origin = .device
        step = .chooser
    }

    /// Report a scanner-level failure (VisionKit cancel / camera error /
    /// unsupported device). Public so the view's `onError` can call it.
    func report(_ failure: Failure) {
        self.failure = failure
        step = .chooser
    }

    // MARK: - Batch commit

    /// Write every included, committable row through `LabsStore.createLab`,
    /// each under its own STABLE idempotency key.
    ///
    /// Rows that land are dropped from ``rows``; rows that fail stay, so a
    /// second tap of Save retries only those — under the same keys, so a row
    /// that actually reached the server on the first pass is deduped rather
    /// than duplicated. Returns `true` when everything landed.
    @discardableResult
    func commit() async -> Bool {
        guard step == .review else { return false }
        let batch = rows.filter { $0.isIncluded && $0.isCommittable }
        guard !batch.isEmpty else { return false }
        step = .saving
        saveSummary = nil
        if origin == .server, let ocrRepository {
            return await commitThroughServer(batch, repository: ocrRepository)
        }

        let takenAtISO = Self.takenAtWire(takenAt)
        var savedIDs: Set<UUID> = []
        var refusals: [UUID: String] = [:]
        for row in batch {
            let ok = await labsStore.createLab(
                Self.body(for: row, takenAt: takenAtISO, landing: landing(of: row)),
                idempotencyKey: row.idempotencyKey,
                // One list reload for the whole batch, not one per row.
                reloadAfterCreate: false
            )
            // Read before the reload below, which clears it.
            if ok { savedIDs.insert(row.id) } else { refusals[row.id] = labsStore.lastError }
        }
        await labsStore.load()

        rows.removeAll { savedIDs.contains($0.id) }
        for index in rows.indices {
            rows[index].refusal = refusals[rows[index].id]
        }
        let saved = savedIDs.count
        if saved == batch.count {
            saveSummary = String(localized: "labs.scan.saved.\(saved)")
            step = .review
            return true
        }
        saveSummary = String(localized: "labs.scan.savedPartial.\(saved).\(batch.count)")
        step = .review
        return false
    }

    /// Writes the confirmed rows through `POST /api/labs/ocr/commit`
    /// (at most 400 per request). Written rows leave the list; a row the
    /// server skipped (already there, or a unit its marker cannot take) stays,
    /// switched off and flagged, so saving again does not repeat it.
    private func commitThroughServer(_ batch: [LabScanRow], repository: LabsOCRRepository) async -> Bool {
        let takenAtISO = Self.takenAtWire(takenAt)
        var written = 0
        var skipped: [LabsOCRCommitResult.Skipped] = []
        var sentIDs: Set<UUID> = []
        for chunk in Self.commitChunks(batch, takenAt: takenAtISO, landing: landing(of:)) {
            let key = commitKeys[chunk.body] ?? IdempotencyKey()
            commitKeys[chunk.body] = key
            guard let result = try? await repository.commit(chunk.body, idempotencyKey: key) else { break }
            written += result.insertedCount
            skipped += result.skipped
            sentIDs.formUnion(chunk.ids)
        }
        if written > 0 { await labsStore.load() }
        let reasons = Dictionary(skipped.map { (Self.normalize($0.analyte), $0.reason) }, uniquingKeysWith: { first, _ in first })
        rows.removeAll { sentIDs.contains($0.id) && reasons[Self.normalize($0.analyte)] == nil }
        for index in rows.indices where sentIDs.contains(rows[index].id) {
            rows[index].isIncluded = false
            rows[index].isLowConfidence = true
            rows[index].refusal = reasons[Self.normalize(rows[index].analyte)].flatMap(LabsRefusal.skippedSentence(reason:))
        }
        saveSummary = Self.serverCommitSummary(
            written: written,
            skipped: skipped.count,
            allSent: sentIDs.count == batch.count,
            batchCount: batch.count
        )
        step = .review
        return sentIDs.count == batch.count && skipped.isEmpty
    }

    /// Flag rows whose analyte repeats inside the batch, or already exists in
    /// the stored results for the chosen sample day. A flag only — the user
    /// decides; a legitimately repeated analyte (two draws, one report) exists.
    private func flagDuplicates() {
        let day = CalendarDate.key(forPicked: takenAt)
        var known = labsStore.labs.compactMap { LabReadingKey($0) }.filter { $0.day == day }
        for index in rows.indices {
            let key = LabReadingKey(markerId: rows[index].biomarkerId, name: rows[index].analyte, day: day)
            // `||`: a server read may already have flagged the row (`duplicateOf`).
            rows[index].isDuplicate = rows[index].isDuplicate || known.contains(where: key.isSameReading)
            known.append(key)
        }
    }

    /// The name as it was read, where neither the name shown for the value nor
    /// the words quoted from the paper say it: a value filed under "CRP" whose
    /// report says "CRP hs". `nil` where the person can read it already.
    nonisolated static func printedName(_ printed: String, shown: String, quote: String) -> String? {
        guard !printed.isEmpty, printed != shown, !quote.contains(printed) else { return nil }
        return printed
    }

    nonisolated static func normalize(_ raw: String) -> String {
        raw
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
    }
}
