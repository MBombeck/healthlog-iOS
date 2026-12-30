import SwiftUI

/// What was read from a document, one section per fact, for the person to
/// take over, discard or leave open (#291). Built like the review of a
/// lab scan: the same fields, the same marker page, the words from the
/// document under each fact. Nothing is written before the check mark.
struct DocumentFactsReviewSheet: View {
    @Environment(\.appContainer) private var container

    let document: InboundDocument
    let store: DocumentsStore

    @State private var review: DocumentFactsReviewStore?

    var body: some View {
        HLSheetScaffold("documents.review.title", action: action, isDirty: review?.isDirty ?? false) {
            Form {
                if let review {
                    content(review)
                } else {
                    HLAsyncListSkeletonRows()
                }
            }
            .hlPageMargins()
            // What is on its way to the server is not edited under it.
            .disabled(review?.isSaving ?? false)
            .task { await open() }
        }
    }

    private var action: HLSheetAction {
        guard let review, !review.rows.isEmpty else { return .none }
        return .save(isEnabled: review.canConfirm) {
            let isDone = await review.confirm()
            refreshRecords(review.writtenRecords)
            return isDone
        }
    }

    @ViewBuilder
    private func content(_ review: DocumentFactsReviewStore) -> some View {
        switch review.phase {
        case .loading:
            HLAsyncListSkeletonRows()
        case .failed:
            HLAsyncListErrorRow { await review.load() }
        case .ready where review.rows.isEmpty:
            HLEmptyState(icon: "checkmark.circle", title: "documents.review.empty")
                .hlFreeAreaListRow()
        case .ready:
            facts(review)
        }
    }

    @ViewBuilder
    private func facts(_ review: DocumentFactsReviewStore) -> some View {
        @Bindable var bound = review
        let repeated = review.repeatedIDs
        Section {} footer: {
            VStack(alignment: .leading, spacing: HLSpace.xs) {
                Text("documents.review.hint")
                if let message = review.message {
                    HLFormErrorText(message)
                        .accessibilityIdentifier("documents.review.message")
                }
            }
        }
        ForEach($bound.rows) { $row in
            DocumentFactReviewSection(row: $row, review: review, isKnown: repeated.contains(row.id) || isKnown(row))
        }
    }

    // MARK: - Work

    private func open() async {
        guard review == nil else { return }
        let labs = container?.labsStore
        let next = DocumentFactsReviewStore(
            documentId: document.id,
            documents: store,
            markers: { labs?.biomarkers ?? [] },
            labs: { labs?.labs ?? [] },
            loadLabs: { await labs?.load() }
        )
        review = next
        await next.load()
    }

    /// A condition or a medication the person already keeps: taking the fact
    /// over adds a second entry, so the row says it. Lab values repeat by day
    /// (``DocumentFactsReviewStore/repeatedIDs``).
    private func isKnown(_ row: DocumentFactDraft) -> Bool {
        let kept: [String] = switch row.fact.factType {
        case .condition: container?.illnessStore.episodes.map(\.label) ?? []
        case .medicationStatement: container?.medicationsStore.medications.map(\.name) ?? []
        case .observation, .unknown: []
        }
        let name = LabScanStore.normalize(row.fields.name)
        return kept.contains { LabScanStore.normalize($0) == name }
    }

    /// The lists that show what was just written read themselves again. The
    /// sheet does not wait for them.
    private func refreshRecords(_ written: Set<String>) {
        guard let container, !written.isEmpty else { return }
        Task {
            if written.contains("labResult") { await container.labsStore.load() }
            if written.contains("illnessEpisode") { await container.illnessStore.load() }
            if written.contains("medication") { await container.medicationsStore.load(force: true) }
        }
    }
}

/// One fact: what the document states, the decision, and the fields once they
/// are needed.
private struct DocumentFactReviewSection: View {
    @Binding var row: DocumentFactDraft
    let review: DocumentFactsReviewStore
    let isKnown: Bool

    private var type: ExtractedFactType {
        row.fact.factType
    }

    var body: some View {
        Section {
            summary
            HLFormPicker("documents.review.decision", selection: $row.decision, options: DocumentFactDraft.Decision.allCases) {
                Text($0.label)
            }
            .accessibilityIdentifier("documents.review.decision")
            if row.decision == .approve {
                if row.showsFields {
                    fields
                } else {
                    HLLinkButton("Edit", alignment: .leading) { row.isEditing = true }
                        .accessibilityIdentifier("documents.review.edit")
                }
                problem
                if type == .medicationStatement {
                    Text("documents.review.medicationNote")
                        .hlText(.note)
                }
            }
        } header: {
            flags
        } footer: {
            sourceLines
        }
        .hlFormRowSurface()
    }

    // MARK: - What the document states

    /// Name and value; while the fields stand open they say both, and the row
    /// only names the kind.
    @ViewBuilder
    private var summary: some View {
        if row.decision == .approve, row.showsFields {
            HLRow(title: Text(type.label))
        } else {
            HLRow(
                title: Text(verbatim: shownName),
                detail: HLRowDetail.text([String(localized: type.label), dayText]),
                value: valueText.map { Text(verbatim: $0) }
            )
            .accessibilityElement(children: .combine)
        }
    }

    private var dayText: String? {
        DocumentFactDraft.dayKey(type).map { _ in
            DocumentFormat.mediumDate(DocumentDetailScreen.formatDay(row.fields.day))
        }
    }

    private var valueText: String? {
        let fields = row.fields
        let text = switch type {
        case .observation where fields.resultType == .qualitative: fields.valueText
        case .observation: LabUnit.appending(fields.noUnit ? nil : fields.unit, to: fields.value)
        case .medicationStatement: fields.dose
        case .condition, .unknown: ""
        }
        return text.isEmpty ? nil : text
    }

    private var linkedMarker: BiomarkerDTO? {
        review.marker(id: row.fields.biomarkerId)
    }

    /// Where the value goes: a linked one by its marker's name.
    private var shownName: String {
        linkedMarker?.name ?? row.fields.name
    }

    @ViewBuilder
    private var flags: some View {
        if row.needsCheck || isKnown {
            HStack(spacing: HLSpace.sm) {
                if row.needsCheck { HLBadge(String(localized: "labs.scan.flag.lowConfidence"), tone: .info) }
                if isKnown { HLBadge(String(localized: "labs.scan.flag.duplicate"), tone: .info) }
            }
        }
    }

    /// The words of the document, to compare with, and the name as read
    /// where nothing else here says it.
    private var sourceLines: some View {
        VStack(alignment: .leading, spacing: HLSpace.xxs) {
            if let quote = row.fact.quote {
                Text(verbatim: quote)
            }
            if let printed = LabScanStore.printedName(row.read.name, shown: shownName, quote: row.fact.quote ?? "") {
                Text(verbatim: printed)
                    .accessibilityIdentifier("documents.review.printedName")
            }
            if let range = row.fact.data["referenceText"]?.stringValue, !range.isEmpty {
                Text("documents.review.statedRange \(range)")
            }
        }
        .hlText(.footnote)
    }

    // MARK: - Fields

    @ViewBuilder
    private var fields: some View {
        if type == .observation { markerLink }
        // A linked value goes by its marker's name.
        if row.fields.biomarkerId == nil {
            HLFormField(type.nameLabel) {
                TextField(type.nameLabel, text: $row.fields.name)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("documents.review.name")
            }
        }
        if type == .observation { result }
        if type == .medicationStatement {
            HLFormField("med.form.dose.label") {
                TextField("med.form.dose.label", text: $row.fields.dose)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("documents.review.dose")
            }
        }
        if DocumentFactDraft.dayKey(type) != nil {
            DatePicker(selection: $row.fields.day, displayedComponents: .date) {
                HLRowTitle(type == .condition ? "illness.add.section.onset" : "documents.assist.suggestedDate")
            }
            // The day as the wire names it (UTC midnight), in every zone.
            .environment(\.timeZone, DocumentDetailScreen.filingPickerTimeZone)
            .accessibilityIdentifier("documents.review.day")
        }
    }

    @ViewBuilder
    private var markerLink: some View {
        if row.fact.takesMarker, row.fields.biomarkerId != nil || !review.markers(for: row, matching: "").isEmpty {
            NavigationLink {
                LabScanMarkerPicker(
                    markers: { review.markers(for: row, matching: $0) },
                    selectedID: row.fields.biomarkerId,
                    // The server files the value under the marker it found by
                    // name; another one can be chosen, "none" it cannot.
                    allowsNone: row.fact.biomarkerId == nil,
                    choose: { row.fields.biomarkerId = $0?.id }
                )
            } label: {
                LabeledContent {
                    Text(verbatim: linkedMarker?.name
                        ?? (row.fields.biomarkerId == nil ? LabScanMarkerPicker.noneTitle : row.fields.name))
                        .hlText(.factLabel)
                } label: {
                    HLRowTitle("labs.add.biomarker.section")
                }
            }
            .accessibilityIdentifier("documents.review.marker")
        }
    }

    @ViewBuilder
    private var result: some View {
        LabResultTypePicker(resultType: $row.fields.resultType)
        switch row.fields.resultType {
        case .numeric:
            HLFormField("labs.add.value") {
                TextField("labs.add.value", text: $row.fields.value)
                    .keyboardType(.decimalPad)
                    .accessibilityIdentifier("documents.review.value")
            }
            HLFormField("labs.add.unit") {
                TextField(
                    "labs.add.unit",
                    text: LabUnit.fieldBinding(typed: $row.fields.unit, noUnit: row.fields.noUnit)
                )
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .disabled(row.fields.noUnit)
                .accessibilityIdentifier("documents.review.unit")
            }
            if LabUnit.offersNoUnit(current: row.fields.noUnit ? LabUnit.unity : nil) {
                LabNoUnitToggle(isOn: $row.fields.noUnit)
            }
        case .qualitative:
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                TextField("labs.form.qualitativePlaceholder", text: $row.fields.valueText)
                    .accessibilityIdentifier("documents.review.valueText")
                LabQualitativeSuggestionChips(text: $row.fields.valueText)
            }
        }
    }

    // MARK: - What stands in the way

    @ViewBuilder
    private var problem: some View {
        if let failure = row.failure {
            HLFormErrorText(failure.message)
                .accessibilityIdentifier("documents.review.failure")
        } else if row.missing == .unit {
            HLFormErrorText(DocumentFactDraft.Failure.unitRequired.message)
        } else if row.missing == .content {
            HLFormErrorText(String(localized: "documents.review.missing"))
        } else if row.needsCheck {
            Text("documents.review.needsCheck")
                .hlText(.note)
        }
    }
}

private extension DocumentFactDraft.Decision {
    var label: LocalizedStringResource {
        switch self {
        case .approve: "documents.review.approve"
        case .reject: "documents.review.reject"
        case .later: "documents.review.later"
        }
    }
}

private extension ExtractedFactType {
    var label: LocalizedStringResource {
        switch self {
        case .condition: "related.kind.conditionEpisode"
        case .medicationStatement: "related.kind.medication"
        case .observation, .unknown: "related.kind.labResult"
        }
    }

    var nameLabel: LocalizedStringKey {
        self == .observation ? "labs.scan.review.analyte" : "Name"
    }
}
