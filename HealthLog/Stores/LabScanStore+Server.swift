import Foundation

// The create bodies, the catalog match and the server-read mapping of
// the lab-report scan, split out of `LabScanStore.swift` (type body length).

extension LabScanStore {
    /// Map one reviewed row onto the create body. A linked row sends only the
    /// biomarker id + result (the server resolves analyte / unit / range), and
    /// the printed unit where it is not the marker's: the server converts it or
    /// refuses the row, it never stores the number under another unit. A
    /// free-text row sends its own fields. The server files that row by its name;
    /// `landing` is the marker the name reaches, see ``landing(ofName:in:)``.
    ///
    /// `source: "OCR"` is the provenance marker the server has accepted since
    /// v1.25 and that the client never produced until now.
    static func body(for row: LabScanRow, takenAt: String, landing: BiomarkerDTO? = nil) -> LabResultCreate {
        let numeric: Double?
        let qualitative: String?
        switch row.resultType {
        case .numeric:
            numeric = LocaleDecimalParser.parse(row.value)
            qualitative = nil
        case .qualitative:
            numeric = nil
            qualitative = row.sentText(landing: landing)
        }
        if let biomarkerId = row.biomarkerId {
            return LabResultCreate(
                biomarkerId: biomarkerId,
                value: numeric,
                valueText: qualitative,
                unit: numeric == nil ? nil : linkedUnit(of: row),
                takenAt: takenAt,
                source: "OCR"
            )
        }
        return LabResultCreate(
            analyte: row.analyte.trimmingCharacters(in: .whitespaces),
            value: numeric,
            valueText: qualitative,
            unit: LabUnit.wire(typed: row.unit, noUnit: row.noUnit),
            referenceLow: LocaleDecimalParser.parse(row.referenceLow),
            referenceHigh: LocaleDecimalParser.parse(row.referenceHigh),
            takenAt: takenAt,
            source: "OCR"
        )
    }

    /// The unit a linked row sends: the printed one, unless it is the
    /// marker's own or the marker's unit is not known. Spelling is the
    /// server's business: it knows "mg/dl" and tells "G/L" from "g/L".
    private static func linkedUnit(of row: LabScanRow) -> String? {
        guard let markerUnit = row.markerUnit else { return nil }
        return LabPrintedUnit.sent(row.unit, markerUnit: markerUnit)
    }

    // MARK: - Analyte matching

    /// Resolve an OCR'd analyte name against the user's biomarker catalog.
    ///
    /// Tier 1 — an exact (case/diacritic-insensitive) name match on a catalog
    /// marker, or on a spelling the person gave it: link it, and the server
    /// owns unit + range.
    /// Tier 2 — no catalog marker, but the name maps onto a known catalogue
    /// slug: keep it free-text but rewrite the analyte to the slug's canonical
    /// display name so repeated scans of the same panel converge on one name.
    ///
    /// Neither tier joins two samples (``mixesSpecimens(printed:marker:)``);
    /// `rawLine` is the line as read, which may name the sample beside the
    /// name, and `section` the heading above it. Markers of the same sample
    /// come first; only then the one of the printed name whose panel says
    /// another sample, which the review flags.
    static func match(
        analyte: String,
        rawLine: String = "",
        section: String? = nil,
        in catalog: [BiomarkerDTO]
    ) -> (biomarkerId: String?, canonicalName: String?) {
        let printed = PrintedAnalyte(name: analyte, line: rawLine, section: section)
        guard !normalize(analyte).isEmpty else { return (nil, nil) }
        let sameSample = catalog.filter { $0.specimen == printed.specimen }
        if let exact = sameSample.first(where: printed.isName(of:)) { return (exact.id, nil) }
        let slug = BiomarkerExplainer.slug(forName: analyte)
        if let slug, let viaSlug = sameSample.first(where: { BiomarkerExplainer.slug(forName: $0.name) == slug }) {
            return (viaSlug.id, nil)
        }
        if let named = catalog.first(where: { printed.isName(of: $0) && !mixesSpecimens(printed: printed, marker: $0) }) {
            return (named.id, nil)
        }
        // The catalogue's names are blood values.
        guard printed.specimen == nil, let slug else { return (nil, nil) }
        return (nil, BiomarkerExplainer.canonicalDisplayName(forSlug: slug))
    }

    /// The marker the server files a row without a link under, by its name
    /// alone: the marker of that name or spelling, else the one of the same
    /// catalogue value (`resolveInIndex`). `nil` where a new marker is made.
    static func landing(ofName name: String, in catalog: [BiomarkerDTO]) -> BiomarkerDTO? {
        let printed = PrintedAnalyte(name: name)
        guard !normalize(name).isEmpty else { return nil }
        if let named = catalog.first(where: printed.isName(of:)) { return named }
        guard printed.specimen == nil, let slug = BiomarkerExplainer.slug(forName: name) else { return nil }
        return catalog.first { BiomarkerExplainer.slug(forName: $0.name) == slug }
    }

    /// ``landing(ofName:in:)`` for a row of this scan; `nil` on a linked row.
    func landing(of row: LabScanRow) -> BiomarkerDTO? {
        row.isLinked ? nil : Self.landing(ofName: row.analyte, in: labs.biomarkers)
    }

    /// Flags a row the person has to look at because of its sample: Save would
    /// put it under a marker of another sample, linked or by its name; or only
    /// the heading above it names the sample, and the name alone would have
    /// been a blood marker of theirs.
    func flaggedAcrossSamples(_ row: LabScanRow, printed: PrintedAnalyte) -> LabScanRow {
        let target = row.biomarkerId.flatMap(marker(id:)) ?? landing(of: row)
        let joinsAnother = target.map { $0.specimen != row.specimen } ?? false
        let leavesBlood = printed.isFromHeading
            && Self.landing(ofName: printed.name, in: labs.biomarkers.filter { $0.specimen == nil }) != nil
        guard joinsAnother || leavesBlood else { return row }
        var row = row
        row.isLowConfidence = true
        return row
    }

    /// A name as printed, with the sample the report states for it.
    struct PrintedAnalyte {
        let name: String
        let specimen: LabSpecimen?
        /// Neither the name nor its line says the sample, only the heading.
        let isFromHeading: Bool

        init(name: String, line: String = "", section: String? = nil) {
            self.name = name
            specimen = LabSpecimen.of(name: name, line: line, section: section)
            isFromHeading = specimen != nil && LabSpecimen.of(name: name, line: line) == nil
        }

        /// The marker's own name or one of its other spellings, as printed or
        /// with the sample behind it ("Glukose (Urin)", ``LabSpecimen/naming(_:)``).
        func isName(of marker: BiomarkerDTO) -> Bool {
            let needles = Set([name, specimen?.naming(name)].compactMap(\.self).map(LabScanStore.normalize))
            return ([marker.name] + marker.aliases).contains { needles.contains(LabScanStore.normalize($0)) }
        }
    }

    /// Whether linking would put a value of one sample under a marker of
    /// another. A marker whose sample only its panel names ("pH" under
    /// "Urinstatus") still takes a line printed exactly like it, flagged for a
    /// look: the server would file it there by its name anyway.
    static func mixesSpecimens(printed: PrintedAnalyte, marker: BiomarkerDTO) -> Bool {
        if printed.specimen == marker.specimen { return false }
        return printed.specimen != nil || !printed.isName(of: marker)
    }

    // MARK: - LAB-OCR server read

    /// The report date a server read found, when it is a real day that is not
    /// in the future. `YYYY-MM-DD` or a full ISO instant.
    ///
    /// A stated day (a bare key, or an instant on a UTC midnight or noon
    /// anchor) becomes noon of that day in `calendar` (``CalendarDate``), so
    /// the day-only picker shows it, and ``takenAtWire(_:dateOnly:calendar:)``
    /// sends it, as the report names it in every zone. Read as an instant, the
    /// UTC midnight of a bare key was the evening before west of UTC. Today's
    /// report is clamped to `bound`, never refused for its noon.
    static func reportDate(_ raw: String?, notAfter bound: Date, calendar: Calendar = .current) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let full = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date: Date
        if let instant = full.date(from: raw) ?? fractional.date(from: raw) {
            date = CalendarDate.isAnchor(instant) ? CalendarDate.localDay(ofStored: instant, calendar: calendar) : instant
        } else if let day = CalendarDate.localDay(String(raw.prefix(10)), calendar: calendar) {
            date = day
        } else {
            return nil
        }
        guard calendar.startOfDay(for: date) <= bound else { return nil }
        return min(date, bound)
    }

    /// The sample day of the batch as it goes on the wire, for `POST
    /// /api/labs` and the OCR commit rows. With `records.date-only-input`
    /// (server 1.50.0) the picked day's `YYYY-MM-DD`: the picker shows a day
    /// only, and the server allows today in the profile's zone. Without the
    /// key the picked instant as before.
    static func takenAtWire(_ takenAt: Date, dateOnly: Bool = DateOnlyInput.isOpen(), calendar: Calendar = .current) -> String {
        dateOnly ? CalendarDate.key(forPicked: takenAt, calendar: calendar) : ISO8601DateFormatter().string(from: takenAt)
    }

    /// The commit requests for a batch, at most 400 rows each.
    static func commitChunks(
        _ batch: [LabScanRow],
        takenAt: String,
        landing: (LabScanRow) -> BiomarkerDTO? = { _ in nil }
    ) -> [(ids: [UUID], body: LabsOCRCommitRequest)] {
        let size = LabsOCRCommitRequest.maxRows
        return stride(from: 0, to: batch.count, by: size).map { start in
            let slice = batch[start ..< min(start + size, batch.count)]
            return (slice.map(\.id), LabsOCRCommitRequest(rows: slice.map {
                commitRow(for: $0, takenAt: takenAt, landing: landing($0))
            }))
        }
    }

    /// One confirmed row for `POST /api/labs/ocr/commit`. A numeric reading
    /// carries its unit: the one typed, the unity `"1"` only when the person
    /// switched "No unit" on, else (linked rows) the marker's own. A linked
    /// row names its marker AND carries the window the report printed: the
    /// server stores it on the reading and grades against it first
    /// (`labs/ocr/commit/route.ts`, Bughunt 3 M7), converting it with the
    /// value when the marker keeps another unit.
    static func commitRow(for row: LabScanRow, takenAt: String, landing: BiomarkerDTO? = nil) -> LabsOCRCommitRequest.Row {
        let analyte = row.analyte.trimmingCharacters(in: .whitespaces)
        let rememberAlias: Bool? = row.isLinked && row.joinsSamples ? false : nil
        switch row.resultType {
        case .numeric:
            return LabsOCRCommitRequest.Row(
                analyte: analyte,
                value: LocaleDecimalParser.parse(row.value),
                valueText: nil,
                unit: LabUnit.wire(typed: row.unit, noUnit: row.noUnit) ?? (row.isLinked ? row.markerUnit : nil),
                referenceLow: LocaleDecimalParser.parse(row.referenceLow),
                referenceHigh: LocaleDecimalParser.parse(row.referenceHigh),
                referenceText: row.referenceText,
                takenAt: takenAt,
                biomarkerId: row.biomarkerId,
                rememberAlias: rememberAlias
            )
        case .qualitative:
            return LabsOCRCommitRequest.Row(
                analyte: analyte,
                value: nil,
                valueText: row.sentText(landing: landing),
                // The unit a new marker starts with.
                unit: row.isBound && !row.isLinked && landing == nil ? LabUnit.wire(typed: row.unit, noUnit: row.noUnit) : nil,
                referenceLow: nil,
                referenceHigh: nil,
                referenceText: row.referenceText,
                takenAt: takenAt,
                biomarkerId: row.biomarkerId,
                rememberAlias: rememberAlias
            )
        }
    }

    /// The already-localized line after a server commit.
    static func serverCommitSummary(written: Int, skipped: Int, allSent: Bool, batchCount: Int) -> String {
        if !allSent {
            return written == 0 && skipped == 0
                ? String(localized: "labs.ocr.saveFailed")
                : String(localized: "labs.scan.savedPartial.\(written).\(batchCount)")
        }
        if skipped > 0 {
            return String(localized: "labs.ocr.savedSkipped.\(written).\(skipped)")
        }
        return String(localized: "labs.scan.saved.\(written)")
    }
}

extension LabScanRow {
    /// One row a server read proposed. The same rules as a row read
    /// on the device: a bare "1" is not the person saying "no unit" (field
    /// empty, row flagged), weak fields and repeats are flagged, never dropped.
    /// The sample goes behind the name where the name leaves it out.
    init(server proposed: LabsOCRRow, biomarkerId: String?, specimen: LabSpecimen? = nil) {
        let isQualitative = proposed.value == nil && proposed.valueText != nil
        let readUnity = LabUnit.isUnity(proposed.unit)
        let unitDiffers = biomarkerId != nil && proposed.markerUnit != nil && proposed.unit != nil &&
            proposed.unit?.lowercased() != proposed.markerUnit?.lowercased()
        self.specimen = specimen ?? LabSpecimen.stated(in: proposed.analyte)
        analyte = self.specimen?.naming(proposed.analyte) ?? proposed.analyte
        resultType = isQualitative ? .qualitative : .numeric
        value = proposed.value.map { Self.editableNumber($0) } ?? ""
        qualitativeText = proposed.valueText ?? ""
        unit = readUnity ? "" : proposed.unit ?? ""
        referenceLow = proposed.referenceLow.map { Self.editableNumber($0) } ?? ""
        referenceHigh = proposed.referenceHigh.map { Self.editableNumber($0) } ?? ""
        referenceText = proposed.referenceText
        markerUnit = proposed.markerUnit
        markerUnits = proposed.markerUnits
        requiresUnit = true
        self.biomarkerId = biomarkerId
        isLowConfidence = readUnity || unitDiffers || (proposed.confidence?.isWeak ?? false)
        isDuplicate = proposed.duplicateOf != nil
        rawLine = proposed.referenceText.map { String(localized: "labs.ocr.review.printedRange.\($0)") } ?? ""
    }

    /// The result is a bound ("< 0,5"), a number in all but its shape.
    var isBound: Bool {
        guard resultType == .qualitative else { return false }
        let tokens = qualitativeText.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty, let bound = LabReportParser.comparatorResult(tokens: tokens, at: 0) else { return false }
        return bound.nextIndex == tokens.count
    }

    /// A number and a bound have a unit, a word ("negativ") has none.
    var takesUnit: Bool {
        resultType == .numeric || isBound
    }

    /// A text result as it is saved. The server keeps no unit beside a text, so
    /// a bound printed in another unit than its marker's carries it along:
    /// "< 0,5 mmol/l", never a bare "< 0,5" under a marker in mg/dL.
    func sentText(landing: BiomarkerDTO? = nil) -> String {
        let text = qualitativeText.trimmingCharacters(in: .whitespaces)
        guard isBound, isLinked || landing != nil, !noUnit else { return text }
        let printed = unit.trimmingCharacters(in: .whitespaces)
        guard !printed.isEmpty, !LabUnit.sameSpelling(printed, (isLinked ? markerUnit : landing?.unit) ?? "") else { return text }
        return "\(text) \(printed)"
    }
}

extension BiomarkerDTO {
    /// The sample the marker is kept for: what its name states, else its
    /// panel ("Urinstatus"). `nil` is blood.
    var specimen: LabSpecimen? {
        LabSpecimen.stated(in: name) ?? LabSpecimen.ofPanel(panel ?? "")
    }
}
