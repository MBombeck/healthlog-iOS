import SwiftUI

/// Step 3 of the lab-report scan: **review every parsed row before anything is
/// written**.
///
/// This screen is the point of the feature, not a courtesy. OCR misreads
/// decimal separators ("7,4" → "74"), confuses units (`mg/dl` vs `mmol/l`), and
/// occasionally attaches a reference bound to the wrong analyte. Committing
/// parsed readings straight into a health record would be precisely the
/// data-integrity defect this work exists to remove. So:
///
///   * every field is editable — analyte, result, unit, both reference bounds;
///   * every row can be switched off individually and is then never written;
///   * the verbatim OCR line sits under each row so the user can compare
///     against the paper without leaving the screen;
///   * weak parses (`labs.scan.flag.lowConfidence`) and repeats
///     (`labs.scan.flag.duplicate`) are flagged — as *hints*, never as
///     automatic rejections, because both are legitimate often enough.
///
/// A linked row (its analyte matched a catalog biomarker, or the person chose
/// one) leaves unit + range to the marker: the server resolves those from the
/// catalog. The match is a suggestion; every marker can be chosen instead, or
/// none (``LabScanMarkerPicker``, #362).
struct LabScanReviewList: View {
    @Bindable var scan: LabScanStore
    /// The "No unit" switch per row, from server 1.46.6 on.
    @State private var offersNoUnit = LabUnit.offersNoUnit()
    /// The marker and printed unit the units sheet opens on (#221).
    @State private var unitsTarget: UnitsTarget?

    private struct UnitsTarget: Identifiable {
        let marker: BiomarkerDTO
        let unit: String
        var id: String {
            marker.id + "|" + unit
        }
    }

    var body: some View {
        Form {
            headerSection
            ForEach($scan.rows) { $row in
                rowSection(row: $row)
            }
        }
        .hlPageMargins()
        .sheet(item: $unitsTarget, onDismiss: scan.refreshMarkerUnits) { target in
            BiomarkerUnitsSheet(store: scan.labs, marker: target.marker, proposedUnit: target.unit)
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        Section {
            DatePicker(
                selection: $scan.takenAt,
                in: ...scan.takenAtBound,
                displayedComponents: [.date]
            ) {
                HLRowTitle("labs.scan.review.batchDate")
            }
            .accessibilityIdentifier("labs.scan.review.batchDate")
            // Discard the whole batch and photograph the report again. Nothing
            // has been written at this point, so this is a pure local reset.
            HLButton("labs.scan.retake", systemImage: "camera", variant: .secondary) { scan.retake() }
                .accessibilityIdentifier("labs.scan.retake")
                .disabled(scan.step == .saving)
        } header: {
            Text("labs.scan.review.header")
        } footer: {
            VStack(alignment: .leading, spacing: HLSpace.xs) {
                // What a server read could not read, one
                // calm line each, above everything else that is said here.
                ForEach(scan.readLimits, id: \.self) { limit in
                    Text(verbatim: limit.message)
                        .foregroundStyle(HLText.primary)
                        .accessibilityIdentifier("labs.ocr.limit")
                }
                Text("labs.scan.review.footer")
                Text("labs.scan.review.selected.\(scan.includedCount).\(scan.rows.count)")
                if let summary = scan.saveSummary {
                    Text(verbatim: summary)
                        .foregroundStyle(HLText.primary)
                }
            }
        }
        .hlFormRowSurface()
    }

    // MARK: - One reviewable row

    private func rowSection(row: Binding<LabScanRow>) -> some View {
        Section {
            Toggle(isOn: row.isIncluded) {
                HLRowTitle("labs.scan.review.include")
            }
            .accessibilityIdentifier("labs.scan.review.include")

            if row.wrappedValue.isIncluded {
                analyteField(row: row)
                markerLink(row: row)
                LabResultTypePicker(resultType: row.resultType)
                resultField(row: row)
                unitReading(row: row.wrappedValue)
                if row.wrappedValue.showsPrintedUnit, row.wrappedValue.takesUnit {
                    unitField(row: row)
                }
                if !row.wrappedValue.isLinked {
                    unitField(row: row)
                    referenceFields(row: row)
                }
            }
        } header: {
            flags(row: row.wrappedValue)
        } footer: {
            footer(row: row.wrappedValue)
        }
        .hlFormRowSurface()
    }

    @ViewBuilder
    private func analyteField(row: Binding<LabScanRow>) -> some View {
        if !row.wrappedValue.isLinked {
            LabFormField("labs.scan.review.analyte") {
                TextField("labs.scan.review.analyte", text: row.analyte)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
            }
        }
    }

    /// The marker the value goes to, and the way to every other one.
    @ViewBuilder
    private func markerLink(row: Binding<LabScanRow>) -> some View {
        let linked = row.wrappedValue.biomarkerId.flatMap(scan.marker(id:))
        if row.wrappedValue.isLinked || !scan.markers(matching: "").isEmpty {
            NavigationLink {
                LabScanMarkerPicker(scan: scan, row: row)
            } label: {
                LabeledContent {
                    Text(verbatim: linked?.name ?? (row.wrappedValue.isLinked ? row.wrappedValue.analyte : LabScanMarkerPicker.noneTitle))
                        .foregroundStyle(HLText.secondary)
                } label: {
                    HLRowTitle("labs.add.biomarker.section")
                }
            }
            .accessibilityIdentifier("labs.scan.review.marker")
        }
    }

    @ViewBuilder
    private func resultField(row: Binding<LabScanRow>) -> some View {
        switch row.wrappedValue.resultType {
        case .numeric:
            LabFormField("labs.add.value") {
                TextField("labs.add.value", text: row.value)
                    .keyboardType(.decimalPad)
                    .accessibilityIdentifier("labs.scan.review.value")
            }
        case .qualitative:
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                TextField("labs.form.qualitativePlaceholder", text: row.qualitativeText)
                    .accessibilityIdentifier("labs.scan.review.qualitative")
                LabQualitativeSuggestionChips(text: row.qualitativeText)
            }
        }
    }

    @ViewBuilder
    private func unitField(row: Binding<LabScanRow>) -> some View {
        LabFormField("labs.add.unit") {
            TextField("labs.add.unit", text: LabUnit.fieldBinding(typed: row.unit, noUnit: row.wrappedValue.noUnit))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .disabled(row.wrappedValue.noUnit)
        }
        if offersNoUnit, !row.wrappedValue.isLinked {
            LabNoUnitToggle(isOn: row.noUnit)
        }
    }

    /// A linked row printed in another unit than its marker's (server 1.51,
    /// #221): with the person's factor the printed unit and the value Save
    /// will store; without one, the offer to add the unit to the marker.
    @ViewBuilder
    private func unitReading(row: LabScanRow) -> some View {
        if let markerUnit = row.markerUnit, let reading = row.unitReading {
            switch reading {
            case let .converts(factor, stored):
                VStack(alignment: .leading, spacing: HLSpace.xxs) {
                    Text(verbatim: factor.line(markerUnit: markerUnit))
                    if let stored {
                        Text("labs.scan.review.storedAs \(LabScanRow.storedText(stored, unit: markerUnit))")
                    }
                }
                .hlText(.footnote)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("labs.scan.review.unitConverts")
            case let .notTaken(printed):
                if let id = row.biomarkerId, let marker = scan.marker(id: id), BiomarkerUnitFactor.editable(on: marker) {
                    HLLinkButton(
                        Text("labs.scan.review.addUnit \(LabUnit.display(printed)) \(marker.name)"),
                        systemImage: "plus",
                        alignment: .leading
                    ) {
                        unitsTarget = UnitsTarget(marker: marker, unit: printed)
                    }
                    .accessibilityIdentifier("labs.scan.review.addUnit")
                }
            }
        }
    }

    @ViewBuilder
    private func referenceFields(row: Binding<LabScanRow>) -> some View {
        LabFormField("labs.add.referenceLow") {
            TextField("labs.add.referenceLow", text: row.referenceLow)
                .keyboardType(.decimalPad)
        }
        LabFormField("labs.add.referenceHigh") {
            TextField("labs.add.referenceHigh", text: row.referenceHigh)
                .keyboardType(.decimalPad)
        }
    }

    /// Header line: the flags this row carries, if any.
    @ViewBuilder
    private func flags(row: LabScanRow) -> some View {
        let labels = flagLabels(row: row)
        if labels.isEmpty {
            EmptyView()
        } else {
            HStack(spacing: HLSpace.sm) {
                ForEach(labels, id: \.self) { label in
                    HLBadge(label, tone: .info)
                }
            }
        }
    }

    private func flagLabels(row: LabScanRow) -> [String] {
        var labels: [String] = []
        if row.isLowConfidence { labels.append(String(localized: "labs.scan.flag.lowConfidence")) }
        if row.isDuplicate { labels.append(String(localized: "labs.scan.flag.duplicate")) }
        return labels
    }

    /// Footer: the verbatim line the scan read (a server read: the range as
    /// printed). The per-row
    /// "linked to a catalog marker" note is gone (no badge in its place).
    private func footer(row: LabScanRow) -> some View {
        VStack(alignment: .leading, spacing: HLSpace.xxs) {
            if let refusal = row.refusal {
                HLFormErrorText(refusal)
                    .accessibilityIdentifier("labs.scan.review.refusal")
            }
            // "None" chosen, but the name alone puts the value under a marker.
            if row.isIncluded, let marker = scan.landing(of: row) {
                Text("labs.scan.review.landsAt \(marker.name)")
                    .hlText(.note)
                    .accessibilityIdentifier("labs.scan.review.landsAt")
            }
            if !row.rawLine.isEmpty {
                Text(verbatim: row.rawLine)
                    .hlText(.footnote)
            }
            // The name as printed, where only the marker's stands above.
            if let printed = LabScanStore.printedName(
                row.analyte,
                shown: row.biomarkerId.flatMap(scan.marker(id:))?.name ?? row.analyte,
                quote: row.rawLine
            ) {
                Text(verbatim: printed)
                    .hlText(.footnote)
            }
        }
    }
}
