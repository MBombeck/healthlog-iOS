import SwiftUI

/// The emergency plan of a seizure type and its rescue medication in the type
/// sheet (#284, web `RescuePlanFields`). The plan is the person's own
/// agreement with the care team: the app keeps it and suggests nothing. The
/// medication is one of the record's as-needed medications, because the
/// server accepts no other; amount, unit and route follow once one is chosen.
struct SeizureRescuePlanSection: View {
    @Binding var draft: SeizureRescuePlanDraft
    /// The type being edited, for the medication it names today.
    let editing: SeizureTypeDTO?

    @Environment(MedicationsStore.self) private var medications

    private var options: [SeizureRescuePlanDraft.MedicationOption] {
        SeizureRescuePlanDraft.options(medications.medications, editing: editing)
    }

    var body: some View {
        Section {
            TextField("seizures.types.plan", text: $draft.plan, axis: .vertical)
                .lineLimit(3 ... 10)
                .onChange(of: draft.plan) { _, value in
                    if value.count > SeizureRescuePlanDraft.planMax {
                        draft.plan = String(value.prefix(SeizureRescuePlanDraft.planMax))
                    }
                }
                .accessibilityIdentifier("seizures.types.plan")
        } header: {
            Text("seizures.types.plan")
        } footer: {
            Text("seizures.types.planHint")
        }
        .task {
            // The list may not be loaded yet, as in About me.
            if medications.medications.isEmpty { await medications.load() }
        }
        Section {
            Picker(selection: $draft.medicationId) {
                Text("seizures.types.noMedication").tag(nil as String?)
                ForEach(options) { option in
                    Text(verbatim: option.title).tag(Optional(option.id))
                }
            } label: {
                HLRowTitle("seizures.rescue.medication")
            }
            .accessibilityIdentifier("seizures.types.rescueMedication")
            if draft.medicationId != nil {
                HStack(spacing: HLSpace.md) {
                    TextField("seizures.rescue.dose", text: $draft.amount)
                        .keyboardType(.decimalPad)
                        .accessibilityIdentifier("seizures.types.rescueDose")
                    TextField("seizures.rescue.unit", text: $draft.unit)
                        .onChange(of: draft.unit) { _, value in
                            if value.count > SeizureRescuePlanDraft.unitMax {
                                draft.unit = String(value.prefix(SeizureRescuePlanDraft.unitMax))
                            }
                        }
                }
                Picker(selection: $draft.route) {
                    Text("seizures.notRecorded").tag(nil as SeizureRescueRoute?)
                    ForEach(SeizureRescueRoute.choices, id: \.self) { Text($0.label).tag(Optional($0)) }
                } label: {
                    HLRowTitle("seizures.rescue.route")
                }
            }
        } header: {
            Text("seizures.rescue.title")
        } footer: {
            if options.isEmpty { Text("seizures.types.noAsNeeded") }
        }
    }
}

/// The plan fields' state and what a save sends of them. Pure.
struct SeizureRescuePlanDraft: Equatable {
    struct MedicationOption: Identifiable, Equatable {
        let id: String
        let title: String
    }

    /// The server's caps (`SEIZURE_PLAN_MAX`, `doseUnitSchema`, `doseAmountSchema`).
    static let planMax = 2000
    static let unitMax = 20
    static let amountMax = 100_000.0

    var plan: String
    var medicationId: String?
    var amount: String
    var unit: String
    var route: SeizureRescueRoute?

    init(_ type: SeizureTypeDTO?) {
        plan = type?.plan ?? ""
        medicationId = type?.rescueMedicationId
        // Every stored digit: a rounded dose would be a wrong dose.
        amount = type?.rescueDoseAmount.map { HLNumberFormat.decimal($0, maximumFractionDigits: 6) } ?? ""
        unit = type?.rescueDoseUnit ?? ""
        route = type?.rescueRoute == .unrecognized ? nil : type?.rescueRoute
    }

    private var trimmedPlan: String {
        plan.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedAmount: String {
        amount.trimmingCharacters(in: .whitespaces)
    }

    private var trimmedUnit: String {
        unit.trimmingCharacters(in: .whitespaces)
    }

    /// An amount is a number the server takes, or left out.
    var isValid: Bool {
        guard medicationId != nil, !trimmedAmount.isEmpty else { return true }
        guard let value = LocaleDecimalParser.parse(trimmedAmount) else { return false }
        return value > 0 && value <= Self.amountMax
    }

    /// Puts what differs from the stored type into `write`. An untouched
    /// field stays out, so a plan the server could not read is not cleared.
    /// Without a medication there is no dose: taking it out clears the dose.
    func apply(to write: inout SeizureTypeWrite, from type: SeizureTypeDTO?) {
        let stored = SeizureRescuePlanDraft(type)
        if trimmedPlan != stored.trimmedPlan {
            write.rescuePlan = trimmedPlan.isEmpty ? .clear : .set(trimmedPlan)
        }
        if medicationId != stored.medicationId {
            write.rescueMedicationId = medicationId.map { .set($0) } ?? .clear
        }
        guard medicationId != nil else {
            guard stored.medicationId != nil else { return }
            if !stored.amount.isEmpty { write.rescueDoseAmount = .clear }
            if !stored.unit.isEmpty { write.rescueDoseUnit = .clear }
            if type?.rescueRoute != nil { write.rescueRoute = .clear }
            return
        }
        // Compared as typed: the shown text of an untouched dose is no edit.
        if trimmedAmount != stored.trimmedAmount {
            write.rescueDoseAmount = LocaleDecimalParser.parse(trimmedAmount).map { .set($0) } ?? .clear
        }
        if trimmedUnit != stored.trimmedUnit {
            write.rescueDoseUnit = trimmedUnit.isEmpty ? .clear : .set(trimmedUnit)
        }
        if route != stored.route {
            write.rescueRoute = route.map { .set($0) } ?? .clear
        }
    }

    /// The as-needed medications whose intake is tracked, which is what the
    /// server accepts, and the one the type names today even when it no
    /// longer is one of them.
    static func options(_ medications: [Medication], editing: SeizureTypeDTO?) -> [MedicationOption] {
        var options = medications.filter { $0.asNeeded && $0.tracksIntake }.map { medication in
            MedicationOption(
                id: medication.id,
                title: medication.dose.isEmpty ? medication.name : "\(medication.name) (\(medication.dose))"
            )
        }
        if let id = editing?.rescueMedicationId, !options.contains(where: { $0.id == id }) {
            options.append(MedicationOption(
                id: id,
                title: editing?.rescueMedicationName ?? medications.first { $0.id == id }?.name ?? id
            ))
        }
        return options
    }
}
