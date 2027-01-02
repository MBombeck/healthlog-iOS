import SwiftUI

/// Server 1.51 (#221) — the further units of one marker, each with the
/// factor into the marker's own unit.
///
/// A reading sent in one of them is stored converted by the server. The sheet
/// edits the list and saves it with `PUT /api/biomarkers/{id}` and `units`,
/// which replaces the whole set like the aliases next door. Offered only
/// where the server sends `units` (``BiomarkerUnitFactor/editable(on:)``).
struct BiomarkerUnitsSheet: View {
    let store: LabsStore
    let marker: BiomarkerDTO

    @State private var units: [BiomarkerUnitFactor]
    @State private var unitDraft = ""
    @State private var factorDraft = ""
    @State private var inlineError: String?
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case unit, factor
    }

    /// `proposedUnit` fills the unit field, for a scan review row in a unit
    /// the marker does not take yet (#221 point 2).
    init(store: LabsStore, marker: BiomarkerDTO, proposedUnit: String? = nil) {
        self.store = store
        self.marker = marker
        _units = State(initialValue: marker.units ?? [])
        _unitDraft = State(initialValue: proposedUnit ?? "")
    }

    private var changed: Bool {
        units != (marker.units ?? [])
    }

    /// The row the two fields describe, once both hold something the server takes.
    private var draft: BiomarkerUnitFactor? {
        guard let unit = BiomarkerUnitFactor.cleanUnit(unitDraft),
              let factor = BiomarkerUnitFactor.parseFactor(factorDraft) else { return nil }
        return BiomarkerUnitFactor(unit: unit, factor: factor)
    }

    private var canAdd: Bool {
        draft != nil && units.count < BiomarkerUnitFactor.limit
    }

    var body: some View {
        HLSheetScaffold(
            verbatim: marker.name,
            action: .save(isEnabled: changed) { await save() },
            isDirty: changed
        ) {
            Form {
                Group {
                    Section {
                        ForEach(units, id: \.self) { entry in
                            Text(verbatim: entry.line(markerUnit: marker.unit))
                                .monospacedDigit()
                        }
                        .onDelete { units.remove(atOffsets: $0) }
                    } header: {
                        Text("labs.units.header \(LabUnit.display(marker.unit))")
                    }
                    if units.count < BiomarkerUnitFactor.limit {
                        addSection
                    }
                    if let inlineError {
                        Section { HLFormErrorText(inlineError) }
                    }
                }
                .hlFormRowSurface()
            }
            .hlPageMargins()
        }
    }

    private var addSection: some View {
        Section {
            LabFormField("labs.units.unitLabel") {
                TextField("labs.units.unitPlaceholder", text: $unitDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .unit)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .factor }
                    .accessibilityIdentifier("labs.units.unitField")
            }
            LabFormField("labs.units.factorLabel") {
                TextField("labs.units.factorLabel", text: $factorDraft)
                    .keyboardType(.decimalPad)
                    .focused($focusedField, equals: .factor)
                    .accessibilityIdentifier("labs.units.factorField")
            }
            if let draft {
                Text(verbatim: draft.line(markerUnit: marker.unit))
                    .hlText(.note)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            HLSettingsActionRow(icon: "plus", title: "labs.units.add", presents: .confirm, action: addDraft)
                .disabled(!canAdd)
                .accessibilityIdentifier("labs.units.add")
        }
    }

    private func addDraft() {
        guard let draft else { return }
        if let clash = BiomarkerUnitFactor.clash(draft.unit, markerUnit: marker.unit, units: units) {
            inlineError = clash
            return
        }
        inlineError = nil
        units.append(draft)
        unitDraft = ""
        factorDraft = ""
        focusedField = .unit
    }

    /// Returns `true` when the sheet may close.
    private func save() async -> Bool {
        inlineError = nil
        if await store.setUnits(units, editedFrom: marker.units ?? [], for: marker.id) {
            return true
        }
        inlineError = store.lastError ?? String(localized: "labs.units.saveError")
        return false
    }
}
