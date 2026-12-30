import SwiftUI

/// **C2 (server v1.16.10–.12) — generic supply editor for every medication.**
///
/// Two modes:
///   - **Register** (`item == nil`): pick a container type + set the total unit
///     count + optional printed-expiry, POST `createInventoryItemSchema`.
///   - **Correct** (`item != nil`): absolute remaining-unit correction
///     (`unitsRemaining`), mark first-use, mark used-up, edit printed-expiry,
///     delete. PATCH / DELETE `updateInventoryItemSchema`.
///
/// All write semantics (decrement, state machine, expiry clocks, refund) are
/// server-authoritative — the sheet only posts user intent and the host
/// refetches the list. Units are shown raw (the dose-equivalent conversion is
/// the read-card's job; correcting stock is a unit-level operation).
struct MedicationSupplyEditorSheet: View {
    let medication: Medication
    /// `nil` → register a new container; non-nil → correct an existing one.
    let item: MedicationInventoryItemDTO?

    /// Register intent. Each intent answers the refusal, or `nil` when the
    /// write went out or waits in the outbox (M3: they used to answer
    /// nothing, the host swallowed the error and closed the sheet).
    let onRegister: (MedicationInventoryCreate) async -> HLError?
    /// Correct intent (absolute remaining + flags).
    let onUpdate: (MedicationInventoryPatch) async -> HLError?
    /// Delete intent.
    let onDelete: () async -> HLError?

    @State private var containerType: MedicationContainerType = .other
    /// The unit count; `nil` while the field holds nothing usable.
    @State private var units: Double?
    @State private var unitsState: HLNumberEntry.State = .empty
    @State private var hasExpiry = false
    @State private var expiry: Date = .now
    @State private var isBusy = false
    /// The server's refusal of the last write; the sheet stays open with it.
    @State private var writeError: HLError?
    @State private var writeErrorTick = 0
    @State private var closing = HLClosingAction()

    /// Baselines captured at init so a swipe-down only guards on a real
    /// change (register: the create defaults; correct: the item's values).
    private let initialContainerType: MedicationContainerType
    private let initialUnits: Double?
    private let initialHasExpiry: Bool
    private let initialExpiry: Date

    private var isEditing: Bool {
        item != nil
    }

    /// Any field diverges from its initial baseline.
    private var isDirty: Bool {
        containerType != initialContainerType
            || units != initialUnits
            || hasExpiry != initialHasExpiry
            || (hasExpiry && expiry != initialExpiry)
    }

    init(
        medication: Medication,
        item: MedicationInventoryItemDTO?,
        onRegister: @escaping (MedicationInventoryCreate) async -> HLError?,
        onUpdate: @escaping (MedicationInventoryPatch) async -> HLError?,
        onDelete: @escaping () async -> HLError?
    ) {
        self.medication = medication
        self.item = item
        self.onRegister = onRegister
        self.onUpdate = onUpdate
        self.onDelete = onDelete
        if let item {
            let seededType = item.containerType ?? .other
            let seededUnits = item.unitsRemaining.flatMap(InventorySanity.validUnits)
            let seededHasExpiry = item.printedExpiry != nil
            let seededExpiry = item.printedExpiry ?? .now
            _containerType = State(initialValue: seededType)
            _units = State(initialValue: seededUnits)
            _hasExpiry = State(initialValue: seededHasExpiry)
            _expiry = State(initialValue: seededExpiry)
            initialContainerType = seededType
            initialUnits = seededUnits
            initialHasExpiry = seededHasExpiry
            initialExpiry = seededExpiry
        } else {
            // Register mode — the create defaults are the dirty baseline.
            initialContainerType = .other
            initialUnits = nil
            initialHasExpiry = false
            initialExpiry = .now
        }
    }

    var body: some View {
        HLSheetScaffold(
            isEditing ? "med.inventory.editor.title.edit" : "med.inventory.editor.title.add",
            size: .standard,
            action: isEditing
                ? .save(isEnabled: Self.canSave(units: units) && !isBusy) { await commit() }
                : .add(isEnabled: Self.canSave(units: units) && !isBusy) { await commit() },
            isDirty: isDirty
        ) {
            HLPage {
                summaryCard
                if let writeError {
                    HLFormErrorText(writeError.userFacingDescription)
                        .accessibilityIdentifier("med.inventory.editor.error")
                }
                typeCard
                unitsCard
                expiryCard
                if isEditing {
                    lifecycleCard
                    // Deleting a container is not undoable: it asks first.
                    HLDeleteButton(
                        "med.inventory.editor.delete.cta",
                        form: .page,
                        action: .confirmed(title: "med.inventory.editor.delete.confirm.title") {
                            isBusy = true
                            await report(onDelete())
                            isBusy = false
                        }
                    )
                    .disabled(isBusy)
                    .accessibilityIdentifier("med.inventory.editor.delete")
                }
            }
        }
        .sensoryFeedback(.error, trigger: writeErrorTick)
    }

    private var summaryCard: some View {
        HStack(spacing: HLSpace.xs) {
            Image(systemName: "shippingbox")
                .hlText(.footnote)
                .accessibilityHidden(true)
            Text(medication.dose.isEmpty
                ? medication.name
                : "\(medication.name), \(medication.shownDose)")
                .hlText(.factLabel)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var typeCard: some View {
        HLCard {
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                HLCardLabel("med.inventory.editor.type.label")
                if let fixedType = Self.fixedType(editing: item) {
                    Label(fixedType.localizedLabel, systemImage: fixedType.glyph)
                        .font(.hlBody)
                        .foregroundStyle(HLText.secondary)
                        .accessibilityIdentifier("med.inventory.editor.type.fixed")
                } else {
                    Picker(selection: $containerType) {
                        ForEach(MedicationContainerType.serverCases) { type in
                            Label(type.localizedLabel, systemImage: type.glyph).tag(type)
                        }
                    } label: {
                        HLRowTitle("med.inventory.editor.type.label")
                    }
                    .pickerStyle(.menu)
                    .tint(HLText.secondary)
                    .accessibilityIdentifier("med.inventory.editor.type")
                }
            }
        }
    }

    /// **Issue #40 — the container form is fixed once registered.**
    ///
    /// The server's `PATCH` body (`UpdateMedicationInventoryItemRequest`) has
    /// no `containerType` field, so ``MedicationInventoryPatch`` carries none
    /// either. A picker in correct-mode therefore changed nothing but the
    /// sheet's own state: the person picked Bottle, saved, and the row came
    /// back as Blister. Correct-mode states the stored form instead of
    /// offering one it cannot save.
    ///
    /// Also covers Audit B-4: a form this build cannot name (the decode-only
    /// sentinel) is stated as "Unknown form" rather than a blank menu. A row
    /// without a form (a ≤v1.16.9 payload) is `OTHER` server-side.
    ///
    /// `nil` in register-mode, where the picker feeds the `POST` body.
    nonisolated static func fixedType(editing item: MedicationInventoryItemDTO?) -> MedicationContainerType? {
        guard let item else { return nil }
        return item.containerType ?? .other
    }

    /// A new container holds at least one unit, a correction may reach
    /// zero; neither goes past the cap. Outside the range the field says so
    /// and saving waits.
    nonisolated static func unitsRange(isEditing: Bool) -> ClosedRange<Double> {
        (isEditing ? 0 : 1) ... Double(medicationInventoryUnitsCap)
    }

    /// Saving needs a unit count the field took.
    nonisolated static func canSave(units: Double?) -> Bool {
        units != nil
    }

    /// The count of units, never of doses. Saving waits for a valid number.
    private var unitsCard: some View {
        HLCard {
            HLNumberField(
                isEditing
                    ? "med.inventory.editor.units.remaining.label"
                    : "med.inventory.editor.units.total.label",
                value: $units,
                state: $unitsState,
                unit: .plain,
                range: Self.unitsRange(isEditing: isEditing),
                fractionDigits: 0 ... 2
            )
            .accessibilityIdentifier("med.inventory.editor.units")
        }
    }

    private var expiryCard: some View {
        HLCard {
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                Toggle(isOn: $hasExpiry) {
                    HLRowTitle("med.inventory.editor.expiry.toggle")
                }
                .tint(HLText.secondary)
                if hasExpiry {
                    DatePicker(
                        selection: $expiry,
                        displayedComponents: .date
                    ) {
                        HLRowTitle("med.inventory.editor.expiry.label")
                    }
                    .font(.hlSubhead)
                }
                // **B2 (server v1.33.0)** — state the rule that actually applies to
                // THIS container form. Pen / ampoule run the 30-days-after-opening
                // clock alongside the printed date. Copy only — the server
                // computes `expiresAt`. Every other form expires on the
                // printed date alone, which the date picker already says, so the
                // line appears only for the first-use clock.
                if containerType.usesFirstUseExpiryClock {
                    Text(verbatim: containerType.localizedExpiryRule)
                        .hlText(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("med.inventory.editor.expiry.rule")
                }
            }
        }
    }

    /// Edit-only lifecycle controls: mark first-use (start the in-use clock) +
    /// mark used-up (terminal).
    private var lifecycleCard: some View {
        HLCard {
            VStack(alignment: .leading, spacing: HLSpace.md) {
                HLCardLabel("med.inventory.editor.lifecycle.label")
                if item?.firstUseAt == nil {
                    HLLinkButton("med.inventory.editor.firstuse.cta", systemImage: "play.circle", alignment: .leading) {
                        update(MedicationInventoryPatch(markAsFirstUseAt: .set(.now)))
                    }
                    .disabled(isBusy)
                } else {
                    // The server accepts an explicit `null` on
                    // `markAsFirstUseAt` to DELETE the first-use date, so a
                    // mis-tapped "als geöffnet markieren" is now undoable.
                    HLLinkButton(
                        "med.inventory.editor.firstuse.clear.cta",
                        systemImage: "arrow.uturn.backward.circle",
                        alignment: .leading
                    ) {
                        update(MedicationInventoryPatch(markAsFirstUseAt: .clear))
                    }
                    .disabled(isBusy)
                    .accessibilityIdentifier("med.inventory.editor.firstuse.clear")
                }
                HLLinkButton("med.inventory.editor.usedup.cta", systemImage: "checkmark.circle", alignment: .leading) {
                    update(MedicationInventoryPatch(markAsUsedUp: true))
                }
                .disabled(isBusy)
            }
        }
        .hlClosingAction($closing)
    }

    /// Runs one lifecycle patch with the sheet busy while it is out. The host
    /// closes the sheet behind it, so unsaved input asks first.
    private func update(_ patch: MedicationInventoryPatch) {
        closing.run(isDirty: isDirty) {
            Task {
                isBusy = true
                await report(onUpdate(patch))
                isBusy = false
            }
        }
    }

    /// Shows a refusal (with the error haptic) or clears the last one.
    private func report(_ error: HLError?) {
        writeError = error
        if error != nil { writeErrorTick &+= 1 }
    }

    /// **M3 — what a supply write tells the sheet.** `nil` when it landed,
    /// and also when it was queued (a retriable error the outbox keeps and
    /// replays: the change is not lost, so the sheet may close). Any other
    /// error is the server's refusal (422, 403 on a managed profile, a
    /// definitive 5xx) and comes back to stand in the sheet.
    static func writeOutcome(_ write: () async throws -> Void) async -> HLError? {
        do {
            try await write()
            return nil
        } catch let error as HLError {
            return error.shouldPersistToOutbox ? nil : error
        } catch {
            return .unknown(String(describing: error))
        }
    }

    /// **M3, second half — a correction names only what changed.** The
    /// remaining count went out on every save, so changing just the expiry
    /// wrote back the count the sheet opened with and undid an intake booked
    /// since. `nil` when nothing changed at all (no write).
    nonisolated static func correctionPatch(
        units: Double,
        initialUnits: Double?,
        hasExpiry: Bool,
        expiry: Date,
        initialHasExpiry: Bool,
        initialExpiry: Date
    ) -> MedicationInventoryPatch? {
        let expiryField: RecordPatchField<Date> = if hasExpiry {
            !initialHasExpiry || expiry != initialExpiry ? .set(expiry) : .unchanged
        } else {
            // Turning the expiry off on a container that had one is an
            // explicit clear (JSON `null`); an omitted key would keep it.
            initialHasExpiry ? .clear : .unchanged
        }
        let unitsField: Double? = units != initialUnits ? units : nil
        if case .unchanged = expiryField, unitsField == nil { return nil }
        return MedicationInventoryPatch(printedExpiry: expiryField, unitsRemaining: unitsField)
    }

    /// Hands the input to the host; the sheet closes once it went out and
    /// stays open with the server's answer when it was refused.
    private func commit() async -> Bool {
        guard let units else { return false }
        isBusy = true
        defer { isBusy = false }
        let error: HLError?
        if isEditing {
            guard let patch = Self.correctionPatch(
                units: units,
                initialUnits: initialUnits,
                hasExpiry: hasExpiry,
                expiry: expiry,
                initialHasExpiry: initialHasExpiry,
                initialExpiry: initialExpiry
            ) else { return true }
            error = await onUpdate(patch)
        } else {
            error = await onRegister(MedicationInventoryCreate(
                unitsTotal: units,
                containerType: containerType,
                printedExpiry: hasExpiry ? expiry : nil,
                purchasedAt: nil,
                notes: nil
            ))
        }
        report(error)
        return error == nil
    }

    /// `Double?` overload — an UNKNOWN (`nil`) remaining count seeds an
    /// EMPTY field, exactly like a corrupt one: the user types the real count
    /// rather than inheriting a fabricated `0`.
    nonisolated static func unitString(_ value: Double?) -> String {
        guard let value else { return "" }
        return unitString(value)
    }

    nonisolated static func unitString(_ value: Double) -> String {
        // **Editable-field pre-fill.** A corrupt remaining count
        // must never seed the field with a non-finite / negative / absurd value.
        // Unlike a read-only readout we cannot show "—" in a numeric field, so a
        // corrupt value seeds an EMPTY field (the user types the real count) —
        // never a fabricated 0 or wild number that the user might save back.
        guard let safe = InventorySanity.validUnits(value) else { return "" }
        if safe.truncatingRemainder(dividingBy: 1) == 0 {
            return String(Int(safe))
        }
        return HLValueFormat.number(safe, fractionDigits: 0 ... 2)
    }
}
